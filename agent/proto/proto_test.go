package proto_test

import (
	"testing"

	agentpb "github.com/triasbrata/sshbox/agent/proto/gen"
	"google.golang.org/protobuf/proto"
)

// Compile-time check that AgentDaemonServer and UnimplementedAgentDaemonServer
// satisfy the generated gRPC service interface.
var _ agentpb.AgentDaemonServer = (*agentpb.UnimplementedAgentDaemonServer)(nil)

func TestStartTabRequestRoundTrip(t *testing.T) {
	orig := &agentpb.StartTabRequest{
		Ws:             "ws-main",
		Tab:            "tab-1",
		Cwd:            "/home/user/repo",
		Name:           "Agent 1",
		Model:          "claude-sonnet-4-6",
		PermissionMode: "acceptEdits",
		Backend:        "claude",
		Resume:         "550e8400-e29b-41d4-a716-446655440000",
		Idle:           "15m",
		Via:            "grpc",
		ExtraArgs:      []string{"--verbose", "--debug"},
	}

	raw, err := proto.Marshal(orig)
	if err != nil {
		t.Fatalf("Marshal StartTabRequest: %v", err)
	}
	var got agentpb.StartTabRequest
	if err := proto.Unmarshal(raw, &got); err != nil {
		t.Fatalf("Unmarshal StartTabRequest: %v", err)
	}
	if !proto.Equal(orig, &got) {
		t.Fatalf("StartTabRequest round-trip mismatch:\n got: %v\nwant: %v", &got, orig)
	}
}

func TestSwitchBackendRequestRoundTrip(t *testing.T) {
	orig := &agentpb.SwitchBackendRequest{
		Ws:            "ws-main",
		Tab:           "tab-1",
		TargetBackend: "agy",
		Force:         true,
		RequestId:     "req-42",
		DeviceLabel:   "macbook-pro",
	}

	raw, err := proto.Marshal(orig)
	if err != nil {
		t.Fatalf("Marshal SwitchBackendRequest: %v", err)
	}
	var got agentpb.SwitchBackendRequest
	if err := proto.Unmarshal(raw, &got); err != nil {
		t.Fatalf("Unmarshal SwitchBackendRequest: %v", err)
	}
	if !proto.Equal(orig, &got) {
		t.Fatalf("SwitchBackendRequest round-trip mismatch:\n got: %v\nwant: %v", &got, orig)
	}
}

func TestAttachServerMessageRoundTrip(t *testing.T) {
	cases := []struct {
		name string
		msg  *agentpb.AttachServerMessage
	}{
		{
			name: "raw_json",
			msg: &agentpb.AttachServerMessage{
				Seq:         1042,
				TimestampMs: 1735689600123,
				Payload: &agentpb.AttachServerMessage_RawJson{
					RawJson: []byte(`{"type":"assistant","message":{"content":[{"type":"text","text":"hello"}]}}`),
				},
			},
		},
		{
			name: "relay_event",
			msg: &agentpb.AttachServerMessage{
				Seq:         0,
				TimestampMs: 1735689600456,
				Payload: &agentpb.AttachServerMessage_RelayEvent{
					RelayEvent: &agentpb.RelayEvent{
						RelayType: "backend_info",
						Backend:   "agy",
						RequestId: "req-1",
						Capabilities: &agentpb.BackendCapabilities{
							Backend:           "agy",
							Modes:             []string{"default", "auto", "plan"},
							SupportsBypass:    false,
							SupportsUltracode: false,
							SupportsEffort:    true,
						},
						DetailJson: []byte(`{"relay":"backend_info","backend":"agy"}`),
					},
				},
			},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			raw, err := proto.Marshal(tc.msg)
			if err != nil {
				t.Fatalf("Marshal AttachServerMessage (%s): %v", tc.name, err)
			}
			var got agentpb.AttachServerMessage
			if err := proto.Unmarshal(raw, &got); err != nil {
				t.Fatalf("Unmarshal AttachServerMessage (%s): %v", tc.name, err)
			}
			if !proto.Equal(tc.msg, &got) {
				t.Fatalf("AttachServerMessage (%s) round-trip mismatch:\n got: %v\nwant: %v", tc.name, &got, tc.msg)
			}
		})
	}
}

func TestVersionResponseRoundTrip(t *testing.T) {
	orig := &agentpb.VersionResponse{
		Protocol: 1,
		Version:  "2.0.0",
		Pre:      "rc.1",
		Features: []string{"history", "tail", "bring", "limit", "backends", "switch_backend"},
		Backends: []*agentpb.BackendAvailability{
			{
				Id:        "claude",
				Name:      "Claude",
				Available: true,
				Path:      "/usr/local/bin/claude",
				Capabilities: &agentpb.BackendCapabilities{
					Backend:           "claude",
					Modes:             []string{"default", "acceptEdits", "plan", "bypassPermissions"},
					SupportsBypass:    true,
					SupportsUltracode: true,
					SupportsEffort:    true,
				},
			},
			{
				Id:        "agy",
				Name:      "Antigravity",
				Available: true,
				Path:      "/opt/homebrew/bin/agy",
				Capabilities: &agentpb.BackendCapabilities{
					Backend:           "agy",
					Modes:             []string{"default", "auto", "plan"},
					SupportsBypass:    false,
					SupportsUltracode: false,
					SupportsEffort:    true,
				},
			},
		},
	}

	raw, err := proto.Marshal(orig)
	if err != nil {
		t.Fatalf("Marshal VersionResponse: %v", err)
	}
	var got agentpb.VersionResponse
	if err := proto.Unmarshal(raw, &got); err != nil {
		t.Fatalf("Unmarshal VersionResponse: %v", err)
	}
	if !proto.Equal(orig, &got) {
		t.Fatalf("VersionResponse round-trip mismatch:\n got: %v\nwant: %v", &got, orig)
	}
}
