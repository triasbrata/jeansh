// This is a generated file - do not edit.
//
// Generated from wren_agent.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:async' as $async;
import 'dart:core' as $core;

import 'package:grpc/service_api.dart' as $grpc;
import 'package:protobuf/protobuf.dart' as $pb;

import 'wren_agent.pb.dart' as $0;

export 'wren_agent.pb.dart';

/// AgentDaemon is the typed gRPC contract between Wren and the persistent
/// jeansh-agent host daemon (over local unix:// sockets or SSH-bridged streams).
@$pb.GrpcServiceName('wren.agent.v1.AgentDaemon')
class AgentDaemonClient extends $grpc.Client {
  /// The hostname for this service.
  static const $core.String defaultHost = '';

  /// OAuth scopes needed for the client.
  static const $core.List<$core.String> oauthScopes = [
    '',
  ];

  AgentDaemonClient(super.channel, {super.options, super.interceptors});

  /// Returns daemon protocol, version, supported features, and installed backends.
  $grpc.ResponseFuture<$0.VersionResponse> version(
    $0.VersionRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$version, request, options: options);
  }

  /// Probes supported agent backends installed on this host.
  $grpc.ResponseFuture<$0.ListBackendsResponse> listBackends(
    $0.ListBackendsRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$listBackends, request, options: options);
  }

  /// Reads one workspace document (if workspace_id is set) or all workspaces.
  $grpc.ResponseFuture<$0.WorkspacesPayload> getWorkspaces(
    $0.GetWorkspacesRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getWorkspaces, request, options: options);
  }

  /// Persists one or more workspace documents with optional optimistic locking.
  $grpc.ResponseFuture<$0.PutWorkspacesResponse> putWorkspaces(
    $0.WorkspacesPayload request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$putWorkspaces, request, options: options);
  }

  /// Lists known agent tabs on this host (optionally filtered by workspace).
  $grpc.ResponseFuture<$0.ListTabsResponse> listTabs(
    $0.ListTabsRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$listTabs, request, options: options);
  }

  /// Starts (or wakes) an agent tab on this host.
  $grpc.ResponseFuture<$0.StartTabResponse> startTab(
    $0.StartTabRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$startTab, request, options: options);
  }

  /// Stops a running agent tab on this host.
  $grpc.ResponseFuture<$0.StopTabResponse> stopTab(
    $0.StopTabRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$stopTab, request, options: options);
  }

  /// Switches an agent tab between backends (e.g., claude <-> agy).
  $grpc.ResponseFuture<$0.SwitchBackendResponse> switchBackend(
    $0.SwitchBackendRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$switchBackend, request, options: options);
  }

  /// Bidirectional attach stream carrying seq/tail replay, live stream-json & ACP
  /// events, user input, typed control requests, and permission responses.
  $grpc.ResponseStream<$0.AttachServerMessage> attach(
    $async.Stream<$0.AttachClientMessage> request, {
    $grpc.CallOptions? options,
  }) {
    return $createStreamingCall(_$attach, request, options: options);
  }

  /// Reads indexed conversation history (open, page, jump, prompts, changes).
  $grpc.ResponseFuture<$0.GetHistoryResponse> getHistory(
    $0.GetHistoryRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$getHistory, request, options: options);
  }

  /// Searches across workspace transcripts and tab metadata.
  $grpc.ResponseFuture<$0.SearchResponse> search(
    $0.SearchRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$search, request, options: options);
  }

  /// Lists typed user prompts from prior sessions of a tab.
  $grpc.ResponseFuture<$0.ListPromptsResponse> listPrompts(
    $0.ListPromptsRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$listPrompts, request, options: options);
  }

  /// Persistent outbox operations for queued user messages (#1402).
  $grpc.ResponseFuture<$0.OutboxListResponse> outboxList(
    $0.OutboxListRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$outboxList, request, options: options);
  }

  $grpc.ResponseFuture<$0.OutboxAddResponse> outboxAdd(
    $0.OutboxAddRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$outboxAdd, request, options: options);
  }

  $grpc.ResponseFuture<$0.OutboxEditResponse> outboxEdit(
    $0.OutboxEditRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$outboxEdit, request, options: options);
  }

  $grpc.ResponseFuture<$0.OutboxRemoveResponse> outboxRemove(
    $0.OutboxRemoveRequest request, {
    $grpc.CallOptions? options,
  }) {
    return $createUnaryCall(_$outboxRemove, request, options: options);
  }

  /// Bidirectional database bridge stream replacing `jeansh-agent db-bridge`.
  $grpc.ResponseStream<$0.DbBridgeFrame> dbBridge(
    $async.Stream<$0.DbBridgeFrame> request, {
    $grpc.CallOptions? options,
  }) {
    return $createStreamingCall(_$dbBridge, request, options: options);
  }

  // method descriptors

  static final _$version =
      $grpc.ClientMethod<$0.VersionRequest, $0.VersionResponse>(
          '/wren.agent.v1.AgentDaemon/Version',
          ($0.VersionRequest value) => value.writeToBuffer(),
          $0.VersionResponse.fromBuffer);
  static final _$listBackends =
      $grpc.ClientMethod<$0.ListBackendsRequest, $0.ListBackendsResponse>(
          '/wren.agent.v1.AgentDaemon/ListBackends',
          ($0.ListBackendsRequest value) => value.writeToBuffer(),
          $0.ListBackendsResponse.fromBuffer);
  static final _$getWorkspaces =
      $grpc.ClientMethod<$0.GetWorkspacesRequest, $0.WorkspacesPayload>(
          '/wren.agent.v1.AgentDaemon/GetWorkspaces',
          ($0.GetWorkspacesRequest value) => value.writeToBuffer(),
          $0.WorkspacesPayload.fromBuffer);
  static final _$putWorkspaces =
      $grpc.ClientMethod<$0.WorkspacesPayload, $0.PutWorkspacesResponse>(
          '/wren.agent.v1.AgentDaemon/PutWorkspaces',
          ($0.WorkspacesPayload value) => value.writeToBuffer(),
          $0.PutWorkspacesResponse.fromBuffer);
  static final _$listTabs =
      $grpc.ClientMethod<$0.ListTabsRequest, $0.ListTabsResponse>(
          '/wren.agent.v1.AgentDaemon/ListTabs',
          ($0.ListTabsRequest value) => value.writeToBuffer(),
          $0.ListTabsResponse.fromBuffer);
  static final _$startTab =
      $grpc.ClientMethod<$0.StartTabRequest, $0.StartTabResponse>(
          '/wren.agent.v1.AgentDaemon/StartTab',
          ($0.StartTabRequest value) => value.writeToBuffer(),
          $0.StartTabResponse.fromBuffer);
  static final _$stopTab =
      $grpc.ClientMethod<$0.StopTabRequest, $0.StopTabResponse>(
          '/wren.agent.v1.AgentDaemon/StopTab',
          ($0.StopTabRequest value) => value.writeToBuffer(),
          $0.StopTabResponse.fromBuffer);
  static final _$switchBackend =
      $grpc.ClientMethod<$0.SwitchBackendRequest, $0.SwitchBackendResponse>(
          '/wren.agent.v1.AgentDaemon/SwitchBackend',
          ($0.SwitchBackendRequest value) => value.writeToBuffer(),
          $0.SwitchBackendResponse.fromBuffer);
  static final _$attach =
      $grpc.ClientMethod<$0.AttachClientMessage, $0.AttachServerMessage>(
          '/wren.agent.v1.AgentDaemon/Attach',
          ($0.AttachClientMessage value) => value.writeToBuffer(),
          $0.AttachServerMessage.fromBuffer);
  static final _$getHistory =
      $grpc.ClientMethod<$0.GetHistoryRequest, $0.GetHistoryResponse>(
          '/wren.agent.v1.AgentDaemon/GetHistory',
          ($0.GetHistoryRequest value) => value.writeToBuffer(),
          $0.GetHistoryResponse.fromBuffer);
  static final _$search =
      $grpc.ClientMethod<$0.SearchRequest, $0.SearchResponse>(
          '/wren.agent.v1.AgentDaemon/Search',
          ($0.SearchRequest value) => value.writeToBuffer(),
          $0.SearchResponse.fromBuffer);
  static final _$listPrompts =
      $grpc.ClientMethod<$0.ListPromptsRequest, $0.ListPromptsResponse>(
          '/wren.agent.v1.AgentDaemon/ListPrompts',
          ($0.ListPromptsRequest value) => value.writeToBuffer(),
          $0.ListPromptsResponse.fromBuffer);
  static final _$outboxList =
      $grpc.ClientMethod<$0.OutboxListRequest, $0.OutboxListResponse>(
          '/wren.agent.v1.AgentDaemon/OutboxList',
          ($0.OutboxListRequest value) => value.writeToBuffer(),
          $0.OutboxListResponse.fromBuffer);
  static final _$outboxAdd =
      $grpc.ClientMethod<$0.OutboxAddRequest, $0.OutboxAddResponse>(
          '/wren.agent.v1.AgentDaemon/OutboxAdd',
          ($0.OutboxAddRequest value) => value.writeToBuffer(),
          $0.OutboxAddResponse.fromBuffer);
  static final _$outboxEdit =
      $grpc.ClientMethod<$0.OutboxEditRequest, $0.OutboxEditResponse>(
          '/wren.agent.v1.AgentDaemon/OutboxEdit',
          ($0.OutboxEditRequest value) => value.writeToBuffer(),
          $0.OutboxEditResponse.fromBuffer);
  static final _$outboxRemove =
      $grpc.ClientMethod<$0.OutboxRemoveRequest, $0.OutboxRemoveResponse>(
          '/wren.agent.v1.AgentDaemon/OutboxRemove',
          ($0.OutboxRemoveRequest value) => value.writeToBuffer(),
          $0.OutboxRemoveResponse.fromBuffer);
  static final _$dbBridge =
      $grpc.ClientMethod<$0.DbBridgeFrame, $0.DbBridgeFrame>(
          '/wren.agent.v1.AgentDaemon/DbBridge',
          ($0.DbBridgeFrame value) => value.writeToBuffer(),
          $0.DbBridgeFrame.fromBuffer);
}

@$pb.GrpcServiceName('wren.agent.v1.AgentDaemon')
abstract class AgentDaemonServiceBase extends $grpc.Service {
  $core.String get $name => 'wren.agent.v1.AgentDaemon';

  AgentDaemonServiceBase() {
    $addMethod($grpc.ServiceMethod<$0.VersionRequest, $0.VersionResponse>(
        'Version',
        version_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.VersionRequest.fromBuffer(value),
        ($0.VersionResponse value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.ListBackendsRequest, $0.ListBackendsResponse>(
            'ListBackends',
            listBackends_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.ListBackendsRequest.fromBuffer(value),
            ($0.ListBackendsResponse value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.GetWorkspacesRequest, $0.WorkspacesPayload>(
            'GetWorkspaces',
            getWorkspaces_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.GetWorkspacesRequest.fromBuffer(value),
            ($0.WorkspacesPayload value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.WorkspacesPayload, $0.PutWorkspacesResponse>(
            'PutWorkspaces',
            putWorkspaces_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.WorkspacesPayload.fromBuffer(value),
            ($0.PutWorkspacesResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.ListTabsRequest, $0.ListTabsResponse>(
        'ListTabs',
        listTabs_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.ListTabsRequest.fromBuffer(value),
        ($0.ListTabsResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.StartTabRequest, $0.StartTabResponse>(
        'StartTab',
        startTab_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.StartTabRequest.fromBuffer(value),
        ($0.StartTabResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.StopTabRequest, $0.StopTabResponse>(
        'StopTab',
        stopTab_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.StopTabRequest.fromBuffer(value),
        ($0.StopTabResponse value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.SwitchBackendRequest, $0.SwitchBackendResponse>(
            'SwitchBackend',
            switchBackend_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.SwitchBackendRequest.fromBuffer(value),
            ($0.SwitchBackendResponse value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.AttachClientMessage, $0.AttachServerMessage>(
            'Attach',
            attach,
            true,
            true,
            ($core.List<$core.int> value) =>
                $0.AttachClientMessage.fromBuffer(value),
            ($0.AttachServerMessage value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.GetHistoryRequest, $0.GetHistoryResponse>(
        'GetHistory',
        getHistory_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.GetHistoryRequest.fromBuffer(value),
        ($0.GetHistoryResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.SearchRequest, $0.SearchResponse>(
        'Search',
        search_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.SearchRequest.fromBuffer(value),
        ($0.SearchResponse value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.ListPromptsRequest, $0.ListPromptsResponse>(
            'ListPrompts',
            listPrompts_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.ListPromptsRequest.fromBuffer(value),
            ($0.ListPromptsResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.OutboxListRequest, $0.OutboxListResponse>(
        'OutboxList',
        outboxList_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.OutboxListRequest.fromBuffer(value),
        ($0.OutboxListResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.OutboxAddRequest, $0.OutboxAddResponse>(
        'OutboxAdd',
        outboxAdd_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.OutboxAddRequest.fromBuffer(value),
        ($0.OutboxAddResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.OutboxEditRequest, $0.OutboxEditResponse>(
        'OutboxEdit',
        outboxEdit_Pre,
        false,
        false,
        ($core.List<$core.int> value) => $0.OutboxEditRequest.fromBuffer(value),
        ($0.OutboxEditResponse value) => value.writeToBuffer()));
    $addMethod(
        $grpc.ServiceMethod<$0.OutboxRemoveRequest, $0.OutboxRemoveResponse>(
            'OutboxRemove',
            outboxRemove_Pre,
            false,
            false,
            ($core.List<$core.int> value) =>
                $0.OutboxRemoveRequest.fromBuffer(value),
            ($0.OutboxRemoveResponse value) => value.writeToBuffer()));
    $addMethod($grpc.ServiceMethod<$0.DbBridgeFrame, $0.DbBridgeFrame>(
        'DbBridge',
        dbBridge,
        true,
        true,
        ($core.List<$core.int> value) => $0.DbBridgeFrame.fromBuffer(value),
        ($0.DbBridgeFrame value) => value.writeToBuffer()));
  }

  $async.Future<$0.VersionResponse> version_Pre($grpc.ServiceCall $call,
      $async.Future<$0.VersionRequest> $request) async {
    return version($call, await $request);
  }

  $async.Future<$0.VersionResponse> version(
      $grpc.ServiceCall call, $0.VersionRequest request);

  $async.Future<$0.ListBackendsResponse> listBackends_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.ListBackendsRequest> $request) async {
    return listBackends($call, await $request);
  }

  $async.Future<$0.ListBackendsResponse> listBackends(
      $grpc.ServiceCall call, $0.ListBackendsRequest request);

  $async.Future<$0.WorkspacesPayload> getWorkspaces_Pre($grpc.ServiceCall $call,
      $async.Future<$0.GetWorkspacesRequest> $request) async {
    return getWorkspaces($call, await $request);
  }

  $async.Future<$0.WorkspacesPayload> getWorkspaces(
      $grpc.ServiceCall call, $0.GetWorkspacesRequest request);

  $async.Future<$0.PutWorkspacesResponse> putWorkspaces_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.WorkspacesPayload> $request) async {
    return putWorkspaces($call, await $request);
  }

  $async.Future<$0.PutWorkspacesResponse> putWorkspaces(
      $grpc.ServiceCall call, $0.WorkspacesPayload request);

  $async.Future<$0.ListTabsResponse> listTabs_Pre($grpc.ServiceCall $call,
      $async.Future<$0.ListTabsRequest> $request) async {
    return listTabs($call, await $request);
  }

  $async.Future<$0.ListTabsResponse> listTabs(
      $grpc.ServiceCall call, $0.ListTabsRequest request);

  $async.Future<$0.StartTabResponse> startTab_Pre($grpc.ServiceCall $call,
      $async.Future<$0.StartTabRequest> $request) async {
    return startTab($call, await $request);
  }

  $async.Future<$0.StartTabResponse> startTab(
      $grpc.ServiceCall call, $0.StartTabRequest request);

  $async.Future<$0.StopTabResponse> stopTab_Pre($grpc.ServiceCall $call,
      $async.Future<$0.StopTabRequest> $request) async {
    return stopTab($call, await $request);
  }

  $async.Future<$0.StopTabResponse> stopTab(
      $grpc.ServiceCall call, $0.StopTabRequest request);

  $async.Future<$0.SwitchBackendResponse> switchBackend_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.SwitchBackendRequest> $request) async {
    return switchBackend($call, await $request);
  }

  $async.Future<$0.SwitchBackendResponse> switchBackend(
      $grpc.ServiceCall call, $0.SwitchBackendRequest request);

  $async.Stream<$0.AttachServerMessage> attach(
      $grpc.ServiceCall call, $async.Stream<$0.AttachClientMessage> request);

  $async.Future<$0.GetHistoryResponse> getHistory_Pre($grpc.ServiceCall $call,
      $async.Future<$0.GetHistoryRequest> $request) async {
    return getHistory($call, await $request);
  }

  $async.Future<$0.GetHistoryResponse> getHistory(
      $grpc.ServiceCall call, $0.GetHistoryRequest request);

  $async.Future<$0.SearchResponse> search_Pre(
      $grpc.ServiceCall $call, $async.Future<$0.SearchRequest> $request) async {
    return search($call, await $request);
  }

  $async.Future<$0.SearchResponse> search(
      $grpc.ServiceCall call, $0.SearchRequest request);

  $async.Future<$0.ListPromptsResponse> listPrompts_Pre($grpc.ServiceCall $call,
      $async.Future<$0.ListPromptsRequest> $request) async {
    return listPrompts($call, await $request);
  }

  $async.Future<$0.ListPromptsResponse> listPrompts(
      $grpc.ServiceCall call, $0.ListPromptsRequest request);

  $async.Future<$0.OutboxListResponse> outboxList_Pre($grpc.ServiceCall $call,
      $async.Future<$0.OutboxListRequest> $request) async {
    return outboxList($call, await $request);
  }

  $async.Future<$0.OutboxListResponse> outboxList(
      $grpc.ServiceCall call, $0.OutboxListRequest request);

  $async.Future<$0.OutboxAddResponse> outboxAdd_Pre($grpc.ServiceCall $call,
      $async.Future<$0.OutboxAddRequest> $request) async {
    return outboxAdd($call, await $request);
  }

  $async.Future<$0.OutboxAddResponse> outboxAdd(
      $grpc.ServiceCall call, $0.OutboxAddRequest request);

  $async.Future<$0.OutboxEditResponse> outboxEdit_Pre($grpc.ServiceCall $call,
      $async.Future<$0.OutboxEditRequest> $request) async {
    return outboxEdit($call, await $request);
  }

  $async.Future<$0.OutboxEditResponse> outboxEdit(
      $grpc.ServiceCall call, $0.OutboxEditRequest request);

  $async.Future<$0.OutboxRemoveResponse> outboxRemove_Pre(
      $grpc.ServiceCall $call,
      $async.Future<$0.OutboxRemoveRequest> $request) async {
    return outboxRemove($call, await $request);
  }

  $async.Future<$0.OutboxRemoveResponse> outboxRemove(
      $grpc.ServiceCall call, $0.OutboxRemoveRequest request);

  $async.Stream<$0.DbBridgeFrame> dbBridge(
      $grpc.ServiceCall call, $async.Stream<$0.DbBridgeFrame> request);
}
