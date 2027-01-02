package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	agentpb "github.com/triasbrata/sshbox/agent/proto/gen"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

// ---- Workspaces RPCs -------------------------------------------------------

// GetWorkspaces returns one workspace document (when workspace_id is set) or
// all workspace documents on this host, along with host-level workspace prefs.
func (d *Daemon) GetWorkspaces(ctx context.Context, req *agentpb.GetWorkspacesRequest) (*agentpb.WorkspacesPayload, error) {
	prefsBytes, _ := json.Marshal(readPrefs())

	wsID := ""
	if req != nil {
		wsID = req.GetWorkspaceId()
	}
	if wsID != "" {
		if !validID(wsID) {
			return nil, status.Error(codes.InvalidArgument, "workspace_id must match [a-z0-9-]{1,64}")
		}
		b, err := readFileRetry(wsPath(wsID))
		if err != nil {
			if os.IsNotExist(err) {
				return nil, status.Errorf(codes.NotFound, "workspace %s not found", wsID)
			}
			return nil, status.Errorf(codes.Internal, "read workspace %s: %v", wsID, err)
		}
		out, ok := upgradeStored(b)
		if !ok {
			return nil, status.Errorf(codes.Internal, "workspace %s is unreadable", wsID)
		}
		return &agentpb.WorkspacesPayload{
			Workspaces: []*agentpb.WorkspaceDocument{
				{
					Id:          wsID,
					Updated:     jsonString(out, "updated"),
					JsonPayload: append([]byte(nil), out...),
				},
			},
			PrefsJson: prefsBytes,
		}, nil
	}

	entries, _ := os.ReadDir(wsRoot())
	sort.Slice(entries, func(i, j int) bool { return entries[i].Name() < entries[j].Name() })
	docs := make([]*agentpb.WorkspaceDocument, 0, len(entries))
	for _, e := range entries {
		n := e.Name()
		if e.IsDir() || filepath.Ext(n) != ".json" || !validID(n[:len(n)-5]) {
			continue
		}
		id := n[:len(n)-5]
		b, err := readFileRetry(filepath.Join(wsRoot(), n))
		if err != nil || !json.Valid(b) {
			continue
		}
		out, ok := upgradeStored(b)
		if !ok {
			continue
		}
		docs = append(docs, &agentpb.WorkspaceDocument{
			Id:          id,
			Updated:     jsonString(out, "updated"),
			JsonPayload: append([]byte(nil), out...),
		})
	}
	return &agentpb.WorkspacesPayload{
		Workspaces: docs,
		PrefsJson:  prefsBytes,
	}, nil
}

// PutWorkspaces validates and persists one or more workspace documents with
// optional optimistic concurrency checks (if_updated) and optional prefs.
func (d *Daemon) PutWorkspaces(ctx context.Context, req *agentpb.WorkspacesPayload) (*agentpb.PutWorkspacesResponse, error) {
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "workspaces payload is required")
	}

	type pendingDoc struct {
		id        string
		ifUpdated string
		doc       *wsDoc
	}
	pending := make([]pendingDoc, 0, len(req.GetWorkspaces()))
	for _, w := range req.GetWorkspaces() {
		id := w.GetId()
		if !validID(id) {
			return nil, status.Errorf(codes.InvalidArgument, "workspace id %q must match [a-z0-9-]{1,64}", id)
		}
		body := w.GetJsonPayload()
		if len(body) > maxWorkspaceBytes {
			return nil, status.Error(codes.InvalidArgument, "workspace body over 1 MiB")
		}
		parsed, err := validateWS(id, body)
		if err != nil {
			return nil, status.Errorf(codes.InvalidArgument, "invalid workspace %s: %v", id, err)
		}
		pending = append(pending, pendingDoc{
			id:        id,
			ifUpdated: w.GetIfUpdated(),
			doc:       parsed,
		})
	}

	var newPrefs *wsPrefs
	if len(req.GetPrefsJson()) > 0 {
		var p wsPrefs
		if err := json.Unmarshal(req.GetPrefsJson(), &p); err != nil {
			return nil, status.Errorf(codes.InvalidArgument, "invalid prefs_json: %v", err)
		}
		if p.Default == nil {
			p.Default = map[string]string{}
		}
		if p.Archived == nil {
			p.Archived = map[string][]string{}
		}
		newPrefs = &p
	}

	if err := mkPrivDirs(dataRoot(), wsRoot()); err != nil {
		return nil, status.Errorf(codes.Internal, "create workspace dirs: %v", err)
	}
	lk, _, err := lockFile(filepath.Join(wsRoot(), ".lock"), false)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "lock workspaces: %v", err)
	}
	defer lk.Close()

	// Verify optimistic-concurrency preconditions before mutating disk state.
	for _, item := range pending {
		if item.ifUpdated == "" {
			continue
		}
		cur, rerr := readFileRetry(wsPath(item.id))
		var stored struct {
			Updated string `json:"updated"`
		}
		exists := rerr == nil && json.Unmarshal(cur, &stored) == nil
		switch {
		case item.ifUpdated == "new" && exists:
			return &agentpb.PutWorkspacesResponse{
				Conflict:        true,
				ConflictUpdated: stored.Updated,
				Error:           "conflict",
			}, nil
		case item.ifUpdated != "new" && (!exists || stored.Updated != item.ifUpdated):
			return &agentpb.PutWorkspacesResponse{
				Conflict:        true,
				ConflictUpdated: stored.Updated,
				Error:           "conflict",
			}, nil
		}
	}

	saved := make([]*agentpb.WorkspaceDocument, 0, len(pending))
	for _, item := range pending {
		item.doc.Updated = time.Now().UTC().Format("2006-01-02T15:04:05.000000000Z")
		old, had := storedWS(item.id)
		var gone []string
		if had {
			keepColours(old, item.doc)
			keepTabBackend(old, item.doc)
			gone = removedTabs(old, item.doc)
		}
		b, _ := json.Marshal(item.doc)
		if err := writeFileAtomic(wsPath(item.id), append(b, '\n')); err != nil {
			return nil, status.Errorf(codes.Internal, "write workspace %s: %v", item.id, err)
		}
		if err := removeDBAgents(item.id, gone); err != nil {
			return nil, status.Errorf(codes.Internal, "update db grants for %s: %v", item.id, err)
		}
		if had {
			if err := noteClosed(old, item.doc); err != nil {
				fmt.Fprintln(os.Stderr, "jeansh-agent daemon: PutWorkspaces closed.json:", err)
			}
			if len(gone) > 0 {
				pruneHistoryIndexesNow()
			}
		}
		saved = append(saved, &agentpb.WorkspaceDocument{
			Id:          item.id,
			Updated:     item.doc.Updated,
			JsonPayload: b,
		})
	}

	if newPrefs != nil {
		if err := writePrefs(*newPrefs); err != nil {
			return nil, status.Errorf(codes.Internal, "write prefs: %v", err)
		}
	}

	return &agentpb.PutWorkspacesResponse{Workspaces: saved}, nil
}

// ---- History, Search, Prompts RPCs -----------------------------------------

// GetHistory serves indexed conversation history queries (open, page, jump,
// prompts, changes) reusing historyFor over ledger.jsonl or native transcripts.
func (d *Daemon) GetHistory(ctx context.Context, req *agentpb.GetHistoryRequest) (*agentpb.GetHistoryResponse, error) {
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "history request is required")
	}
	verb := req.GetVerb()
	if verb == "" {
		verb = "open"
	}
	if !slices.Contains([]string{"open", "page", "jump", "prompts", "changes"}, verb) {
		return nil, status.Errorf(codes.InvalidArgument, "history: unknown verb %q", verb)
	}
	ws, tab, session := req.GetWs(), req.GetTab(), req.GetSession()
	if (ws != "" || tab != "") && (!validID(ws) || !validID(tab)) {
		return nil, status.Error(codes.InvalidArgument, "history: ws and tab must match [a-z0-9-]{1,64}")
	}
	if session != "" && !validAnySession(session) {
		return nil, status.Error(codes.InvalidArgument, "history: session is not a valid session id")
	}
	if session == "" && (ws == "" || tab == "") {
		return nil, status.Error(codes.InvalidArgument, "history: session or ws/tab is required")
	}

	limit := int(req.GetLimit())
	if limit == 0 {
		limit = 50
	}
	tail := int(req.GetTail())
	if tail == 0 {
		tail = 50
	}
	around := int(req.GetAround())
	if verb == "jump" && around == 0 {
		around = 25
	}

	q := histQuery{
		verb:   verb,
		before: req.GetBeforeId(),
		after:  req.GetAfterId(),
		id:     req.GetJumpId(),
		limit:  limit,
		around: around,
	}
	switch {
	case verb == "open":
		q.limit = tail
	case verb == "prompts" && q.limit > histPrompts:
		q.limit = histPrompts
	}
	if q.limit < 1 || q.limit > histMaxLimit || q.around < 0 || q.around > histMaxLimit {
		return nil, status.Errorf(codes.InvalidArgument, "history: count must be 1..%d", histMaxLimit)
	}
	if verb == "page" && (q.before == "") == (q.after == "") {
		return nil, status.Error(codes.InvalidArgument, "history: page takes before_id or after_id")
	}

	var buf bytes.Buffer
	if err := historyFor(&buf, ws, tab, session, q); err != nil {
		if errors.Is(err, errNotFound) {
			return nil, status.Errorf(codes.NotFound, "history: %v", err)
		}
		return nil, status.Errorf(codes.Internal, "history: %v", err)
	}

	resolvedSession := session
	if resolvedSession == "" && ws != "" && tab != "" {
		if m, err := readMeta(agentDir(ws, tab)); err == nil {
			resolvedSession = m.SessionID
		}
	}

	resp := &agentpb.GetHistoryResponse{
		Session: resolvedSession,
	}
	rawLines := bytes.Split(buf.Bytes(), []byte{'\n'})
	lines := make([][]byte, 0, len(rawLines))
	for _, l := range rawLines {
		l = bytes.TrimSpace(l)
		if len(l) > 0 {
			lines = append(lines, append([]byte(nil), l...))
		}
	}
	if len(lines) == 0 {
		return resp, nil
	}

	resp.MetaJson = lines[0]
	switch verb {
	case "open", "page", "jump":
		var head struct {
			MoreBefore bool   `json:"more_before"`
			MoreAfter  bool   `json:"more_after"`
			Generation string `json:"generation"`
		}
		if json.Unmarshal(lines[0], &head) == nil {
			resp.HasMoreBefore = head.MoreBefore
			resp.HasMoreAfter = head.MoreAfter
			if gen, err := strconv.ParseUint(head.Generation, 16, 64); err == nil {
				resp.Generation = gen
			}
		}
		if len(lines) > 1 {
			resp.EntriesJson = lines[1:]
		}
	case "changes":
		if len(lines) > 1 {
			resp.EntriesJson = lines[1:]
		}
	case "prompts":
		var payload struct {
			Prompts []json.RawMessage `json:"prompts"`
		}
		if json.Unmarshal(lines[0], &payload) == nil && len(payload.Prompts) > 0 {
			entries := make([][]byte, 0, len(payload.Prompts))
			for _, p := range payload.Prompts {
				entries = append(entries, append([]byte(nil), p...))
			}
			resp.EntriesJson = entries
		}
	}
	return resp, nil
}

// Search searches across workspace transcripts and tab metadata, reusing the
// indexed search helpers from search.go.
func (d *Daemon) Search(ctx context.Context, req *agentpb.SearchRequest) (*agentpb.SearchResponse, error) {
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "search request is required")
	}
	wsFilter := req.GetWs()
	if wsFilter != "" && !validID(wsFilter) {
		return nil, status.Error(codes.InvalidArgument, "search: ws must match [a-z0-9-]{1,64}")
	}
	limit := int(req.GetLimit())
	if limit == 0 {
		limit = searchDefaultLimit
	}
	if limit < 1 || limit > 1000 {
		return nil, status.Error(codes.InvalidArgument, "search: limit must be 1..1000")
	}
	words := strings.Fields(foldString(req.GetQuery()))
	if len(words) == 0 {
		return nil, status.Error(codes.InvalidArgument, "search: query is required")
	}

	tabs, allRead := searchTabs(wsFilter)
	col := &collector{limit: limit}
	var scanned int
	var smu sync.Mutex

	for _, t := range tabs {
		if h, ok := metaHit(t, words); ok {
			col.add(h)
		}
	}
	byPath := transcripts(tabs)
	direct := wsFilter != "" && sizeOf(byPath) <= directMax
	index := searchIndex(byPath, words, col, direct)
	from := index.covered
	if direct {
		from = nil
	}
	var indexed int
	behind := index.dirty
	if len(index.listed) > 0 {
		every := tabs
		if wsFilter != "" {
			every, allRead = searchTabs("")
		}
		named := sessionsOf(every)
		behind = behind || slices.ContainsFunc(index.listed, func(p string) bool {
			return byPath[p] == nil && forgotten(p, named, allRead)
		})
	}
	jobs := make(chan string)
	var wg sync.WaitGroup
	workers := runtime.NumCPU()
	if workers > 8 {
		workers = 8
	}
	if workers < 1 {
		workers = 1
	}
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for p := range jobs {
				for _, t := range byPath[p] {
					if scanTranscript(p, from[p], t, words, col) {
						smu.Lock()
						scanned++
						smu.Unlock()
					}
				}
			}
		}()
	}
	var answered int
	for p, ts := range byPath {
		if from[p] > 0 {
			indexed += len(ts)
		}
		if st, err := os.Stat(p); err == nil {
			if from[p] > 0 && st.Size() == from[p] {
				answered += len(ts)
				continue
			}
			behind = behind || index.covered[p] < st.Size()
		}
		jobs <- p
	}
	close(jobs)
	wg.Wait()
	scanned += answered

	hits, truncated := col.result()
	if behind {
		startIndexer()
	}

	pbHits := make([]*agentpb.SearchHit, 0, len(hits))
	for _, h := range hits {
		matches := make([]*agentpb.MatchSpan, 0, len(h.Match))
		for _, m := range h.Match {
			matches = append(matches, &agentpb.MatchSpan{
				Start: int32(m[0]),
				End:   int32(m[1]),
			})
		}
		pbHits = append(pbHits, &agentpb.SearchHit{
			Ws:          h.Ws,
			WsName:      h.WsName,
			Project:     h.Project,
			ProjectName: h.ProjectName,
			Tab:         h.Tab,
			TabName:     h.TabName,
			Session:     h.Session,
			Model:       h.Model,
			Path:        h.Path,
			Uuid:        h.UUID,
			Role:        h.Role,
			Time:        h.Time,
			Snippet:     h.Snippet,
			Matches:     matches,
		})
	}
	return &agentpb.SearchResponse{
		Hits:      pbHits,
		Scanned:   int32(scanned),
		Indexed:   int32(indexed),
		Truncated: truncated,
	}, nil
}

// ListPrompts returns typed user prompts from prior sessions of a tab,
// oldest first, reading from ledger.jsonl when present or native transcripts.
func (d *Daemon) ListPrompts(ctx context.Context, req *agentpb.ListPromptsRequest) (*agentpb.ListPromptsResponse, error) {
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "list prompts request is required")
	}
	ws, tab := req.GetWs(), req.GetTab()
	if !validID(ws) || !validID(tab) {
		return nil, status.Error(codes.InvalidArgument, "prompts: ws and tab must match [a-z0-9-]{1,64}")
	}
	out := []string{}
	dir := agentDir(ws, tab)
	if m, err := readMeta(dir); err == nil {
		var lp string
		if ledgerExists(dir) {
			lp = ledgerPath(dir)
		}
		for i := len(m.Past) - 1; i >= 0 && len(out) < promptsMax; i-- {
			past := m.Past[i]
			if !validAnySession(past) {
				continue
			}
			var ps []string
			if lp != "" {
				ps = sessionPromptsForSession(lp, past)
			}
			if len(ps) == 0 && validSession(past) {
				ps = sessionPrompts(findTranscriptBySession(past))
			}
			out = append(ps, out...)
		}
	}
	if len(out) > promptsMax {
		out = out[len(out)-promptsMax:]
	}
	return &agentpb.ListPromptsResponse{Prompts: out}, nil
}

// ---- Persistent Outbox RPCs ------------------------------------------------

const daemonOutboxFile = "outbox.json"

type outboxRecord struct {
	ID          string          `json:"id"`
	Text        string          `json:"text"`
	Attachments json.RawMessage `json:"attachments,omitempty"`
	CreatedAt   int64           `json:"created_at"`
	UpdatedAt   int64           `json:"updated_at,omitempty"`
	By          string          `json:"by,omitempty"`
}

func (r outboxRecord) toProto(ws, tab string) *agentpb.OutboxItem {
	var att []byte
	if len(r.Attachments) > 0 {
		att = append([]byte(nil), r.Attachments...)
	}
	return &agentpb.OutboxItem{
		Id:              r.ID,
		Ws:              ws,
		Tab:             tab,
		Text:            r.Text,
		DeviceLabel:     r.By,
		CreatedAtMs:     r.CreatedAt,
		UpdatedAtMs:     r.UpdatedAt,
		AttachmentsJson: att,
	}
}

func daemonOutboxPath(ws, tab string) string {
	return filepath.Join(agentDir(ws, tab), daemonOutboxFile)
}

func loadOutboxRecords(ws, tab string) ([]outboxRecord, error) {
	b, err := readFileRetry(daemonOutboxPath(ws, tab))
	if err != nil {
		if os.IsNotExist(err) {
			return []outboxRecord{}, nil
		}
		return nil, err
	}
	b = bytes.TrimSpace(b)
	if len(b) == 0 {
		return []outboxRecord{}, nil
	}
	if b[0] == '[' {
		var items []outboxRecord
		if err := json.Unmarshal(b, &items); err != nil {
			return nil, err
		}
		if items == nil {
			items = []outboxRecord{}
		}
		return items, nil
	}
	var wrapper struct {
		Items []outboxRecord `json:"items"`
	}
	if err := json.Unmarshal(b, &wrapper); err != nil {
		return nil, err
	}
	if wrapper.Items == nil {
		wrapper.Items = []outboxRecord{}
	}
	return wrapper.Items, nil
}

func saveOutboxRecords(ws, tab string, items []outboxRecord) error {
	dir := agentDir(ws, tab)
	if err := mkPrivDirs(agentsRoot(), dir); err != nil {
		return err
	}
	if items == nil {
		items = []outboxRecord{}
	}
	b, err := json.Marshal(items)
	if err != nil {
		return err
	}
	return writeFileAtomic(daemonOutboxPath(ws, tab), append(b, '\n'))
}

// OutboxList returns all queued outbox items persisted for (ws, tab).
func (d *Daemon) OutboxList(ctx context.Context, req *agentpb.OutboxListRequest) (*agentpb.OutboxListResponse, error) {
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "outbox list request is required")
	}
	ws, tab := req.GetWs(), req.GetTab()
	if !validID(ws) || !validID(tab) {
		return nil, status.Error(codes.InvalidArgument, "outbox: ws and tab must match [a-z0-9-]{1,64}")
	}
	d.outboxMu.Lock()
	records, err := loadOutboxRecords(ws, tab)
	d.outboxMu.Unlock()
	if err != nil {
		return nil, status.Errorf(codes.Internal, "outbox list: %v", err)
	}
	items := make([]*agentpb.OutboxItem, 0, len(records))
	for _, r := range records {
		items = append(items, r.toProto(ws, tab))
	}
	return &agentpb.OutboxListResponse{Items: items}, nil
}

// OutboxAdd appends a new queued message to the tab's persistent outbox.json.
func (d *Daemon) OutboxAdd(ctx context.Context, req *agentpb.OutboxAddRequest) (*agentpb.OutboxAddResponse, error) {
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "outbox add request is required")
	}
	ws, tab := req.GetWs(), req.GetTab()
	if !validID(ws) || !validID(tab) {
		return nil, status.Error(codes.InvalidArgument, "outbox: ws and tab must match [a-z0-9-]{1,64}")
	}
	att := bytes.TrimSpace(req.GetAttachmentsJson())
	if req.GetText() == "" && len(att) == 0 {
		return nil, status.Error(codes.InvalidArgument, "outbox: text or attachments_json is required")
	}
	if len(att) > 0 && !json.Valid(att) {
		return nil, status.Error(codes.InvalidArgument, "outbox: attachments_json must be valid JSON")
	}

	nowMs := time.Now().UnixMilli()
	rec := outboxRecord{
		ID:        uuidV4(),
		Text:      req.GetText(),
		CreatedAt: nowMs,
		UpdatedAt: nowMs,
		By:        clientLabel(req.GetDeviceLabel()),
	}
	if len(att) > 0 {
		rec.Attachments = append(json.RawMessage(nil), att...)
	}

	d.outboxMu.Lock()
	defer d.outboxMu.Unlock()
	records, err := loadOutboxRecords(ws, tab)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "outbox add load: %v", err)
	}
	records = append(records, rec)
	if err := saveOutboxRecords(ws, tab, records); err != nil {
		return nil, status.Errorf(codes.Internal, "outbox add save: %v", err)
	}
	return &agentpb.OutboxAddResponse{Item: rec.toProto(ws, tab)}, nil
}

// OutboxEdit updates an existing item in the tab's persistent outbox.json.
func (d *Daemon) OutboxEdit(ctx context.Context, req *agentpb.OutboxEditRequest) (*agentpb.OutboxEditResponse, error) {
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "outbox edit request is required")
	}
	ws, tab, id := req.GetWs(), req.GetTab(), req.GetId()
	if !validID(ws) || !validID(tab) {
		return nil, status.Error(codes.InvalidArgument, "outbox: ws and tab must match [a-z0-9-]{1,64}")
	}
	if id == "" {
		return nil, status.Error(codes.InvalidArgument, "outbox: id is required")
	}
	att := bytes.TrimSpace(req.GetAttachmentsJson())
	if len(att) > 0 && !json.Valid(att) {
		return nil, status.Error(codes.InvalidArgument, "outbox: attachments_json must be valid JSON")
	}

	d.outboxMu.Lock()
	defer d.outboxMu.Unlock()
	records, err := loadOutboxRecords(ws, tab)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "outbox edit load: %v", err)
	}
	idx := -1
	for i := range records {
		if records[i].ID == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		return nil, status.Errorf(codes.NotFound, "outbox item %q not found", id)
	}
	records[idx].Text = req.GetText()
	if len(att) > 0 {
		records[idx].Attachments = append(json.RawMessage(nil), att...)
	}
	records[idx].UpdatedAt = time.Now().UnixMilli()
	if err := saveOutboxRecords(ws, tab, records); err != nil {
		return nil, status.Errorf(codes.Internal, "outbox edit save: %v", err)
	}
	return &agentpb.OutboxEditResponse{Item: records[idx].toProto(ws, tab)}, nil
}

// OutboxRemove deletes an item by id from the tab's persistent outbox.json.
func (d *Daemon) OutboxRemove(ctx context.Context, req *agentpb.OutboxRemoveRequest) (*agentpb.OutboxRemoveResponse, error) {
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "outbox remove request is required")
	}
	ws, tab, id := req.GetWs(), req.GetTab(), req.GetId()
	if !validID(ws) || !validID(tab) {
		return nil, status.Error(codes.InvalidArgument, "outbox: ws and tab must match [a-z0-9-]{1,64}")
	}
	if id == "" {
		return nil, status.Error(codes.InvalidArgument, "outbox: id is required")
	}

	d.outboxMu.Lock()
	defer d.outboxMu.Unlock()
	records, err := loadOutboxRecords(ws, tab)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "outbox remove load: %v", err)
	}
	idx := -1
	for i := range records {
		if records[i].ID == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		return &agentpb.OutboxRemoveResponse{Removed: false}, nil
	}
	records = append(records[:idx], records[idx+1:]...)
	if err := saveOutboxRecords(ws, tab, records); err != nil {
		return nil, status.Errorf(codes.Internal, "outbox remove save: %v", err)
	}
	return &agentpb.OutboxRemoveResponse{Removed: true}, nil
}

// ---- DbBridge Bidirectional Stream RPC -------------------------------------

type grpcBridgeWriter struct {
	mu     sync.Mutex
	stream grpc.BidiStreamingServer[agentpb.DbBridgeFrame, agentpb.DbBridgeFrame]
}

func (w *grpcBridgeWriter) Write(p []byte) (int, error) {
	line := bytes.TrimSpace(p)
	if len(line) == 0 {
		return len(p), nil
	}
	var probe struct {
		T      string `json:"t"`
		ID     string `json:"id"`
		Device string `json:"device"`
	}
	_ = json.Unmarshal(line, &probe)

	w.mu.Lock()
	err := w.stream.Send(&agentpb.DbBridgeFrame{
		Id:          probe.ID,
		Type:        probe.T,
		Device:      probe.Device,
		JsonPayload: append([]byte(nil), line...),
		TimestampMs: time.Now().UnixMilli(),
	})
	w.mu.Unlock()
	if err != nil {
		return 0, err
	}
	return len(p), nil
}

func dbBridgeFrameToJSON(frame *agentpb.DbBridgeFrame) []byte {
	if frame == nil {
		return nil
	}
	if payload := bytes.TrimSpace(frame.GetJsonPayload()); len(payload) > 0 {
		return payload
	}
	m := map[string]any{}
	if frame.GetType() != "" {
		m["t"] = frame.GetType()
	}
	if frame.GetId() != "" {
		m["id"] = frame.GetId()
	}
	if frame.GetDevice() != "" {
		m["device"] = frame.GetDevice()
	}
	if len(m) == 0 {
		return nil
	}
	b, _ := json.Marshal(m)
	return b
}

func listenDBBridgeSocket(dir, name string) (net.Listener, string, error) {
	full := filepath.Join(dir, name)
	if len(full) < 100 {
		ln, err := net.Listen("unix", full)
		if err == nil {
			return ln, full, nil
		}
	}
	chdirMu.Lock()
	defer chdirMu.Unlock()
	origWD, _ := os.Getwd()
	if err := os.Chdir(dir); err != nil {
		return nil, "", err
	}
	ln, err := net.Listen("unix", name)
	if origWD != "" {
		_ = os.Chdir(origWD)
	}
	if err != nil {
		return nil, "", err
	}
	return ln, full, nil
}

// DbBridge serves a bidirectional database bridge stream, exposing a private
// Unix socket under <data>/db/bridges for mcp-db processes just like
// `jeansh-agent db-bridge`.
func (d *Daemon) DbBridge(stream grpc.BidiStreamingServer[agentpb.DbBridgeFrame, agentpb.DbBridgeFrame]) error {
	first, err := stream.Recv()
	if errors.Is(err, io.EOF) {
		return nil
	}
	if err != nil {
		return err
	}

	line := dbBridgeFrameToJSON(first)
	var hello struct {
		T           string   `json:"t"`
		V           int      `json:"v"`
		Device      string   `json:"device"`
		Connections []dbConn `json:"connections"`
		Never       []string `json:"never"`
	}
	if err := json.Unmarshal(line, &hello); err != nil {
		return status.Errorf(codes.InvalidArgument, "db-bridge: invalid hello json: %v", err)
	}
	if hello.T == "" {
		hello.T = first.GetType()
	}
	if hello.Device == "" {
		hello.Device = first.GetDevice()
	}
	if hello.T != "hello" || hello.Device == "" || !plainText(hello.Device, 128) {
		return status.Error(codes.InvalidArgument, "db-bridge: first frame must be a hello with a valid device")
	}

	dir := dbBridgeDir()
	if err := mkPrivDirs(dataRoot(), dir); err != nil {
		return status.Errorf(codes.Internal, "db-bridge: %v", err)
	}
	name := randomID()[:12] + ".sock"
	ln, sock, err := listenDBBridgeSocket(dir, name)
	if err != nil {
		return status.Errorf(codes.Internal, "db-bridge listen: %v", err)
	}
	_ = os.Chmod(sock, 0o600)

	b := &bridge{
		out:     &grpcBridgeWriter{stream: stream},
		clients: map[*bridgeClient]bool{},
		ids:     map[string]*bridgeClient{},
		state: bridgeState{
			T:           "state",
			Device:      hello.Device,
			Connections: validSummaries(hello.Connections),
			Never:       hello.Never,
			Active:      time.Now().UnixMilli(),
		},
	}

	var closeOnce sync.Once
	cleanup := func() {
		closeOnce.Do(func() {
			_ = ln.Close()
			_ = os.Remove(sock)
			b.mu.Lock()
			clients := make([]*bridgeClient, 0, len(b.clients))
			for c := range b.clients {
				clients = append(clients, c)
			}
			b.mu.Unlock()
			for _, c := range clients {
				_ = c.conn.Close()
			}
		})
	}
	defer cleanup()

	stopDaemonCancel := context.AfterFunc(d.ctx, cleanup)
	defer stopDaemonCancel()
	stopStreamCancel := context.AfterFunc(stream.Context(), cleanup)
	defer stopStreamCancel()

	welcome, _ := json.Marshal(map[string]any{
		"t":                "welcome",
		"v":                dbProtocol,
		"host_grants_path": dbRoot(),
	})
	b.toApp(welcome)

	go func() {
		for {
			conn, aerr := ln.Accept()
			if aerr != nil {
				return
			}
			go func(c net.Conn) {
				defer func() {
					if r := recover(); r != nil {
						fmt.Fprintf(os.Stderr, "jeansh-agent daemon: panic in db-bridge client: %v\n%s\n", r, debug.Stack())
						_ = c.Close()
					}
				}()
				b.serveClient(c)
			}(conn)
		}
	}()

	for {
		frame, rerr := stream.Recv()
		if errors.Is(rerr, io.EOF) {
			return nil
		}
		if rerr != nil {
			if stream.Context().Err() != nil || d.ctx.Err() != nil {
				return nil
			}
			return rerr
		}
		if payload := dbBridgeFrameToJSON(frame); len(payload) > 0 {
			b.fromApp(payload)
		}
	}
}
