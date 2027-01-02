// This is a generated file - do not edit.
//
// Generated from wren_agent.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports
// ignore_for_file: unused_import

import 'dart:convert' as $convert;
import 'dart:core' as $core;
import 'dart:typed_data' as $typed_data;

@$core.Deprecated('Use versionRequestDescriptor instead')
const VersionRequest$json = {
  '1': 'VersionRequest',
};

/// Descriptor for `VersionRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List versionRequestDescriptor =
    $convert.base64Decode('Cg5WZXJzaW9uUmVxdWVzdA==');

@$core.Deprecated('Use versionResponseDescriptor instead')
const VersionResponse$json = {
  '1': 'VersionResponse',
  '2': [
    {'1': 'protocol', '3': 1, '4': 1, '5': 5, '10': 'protocol'},
    {'1': 'version', '3': 2, '4': 1, '5': 9, '10': 'version'},
    {'1': 'pre', '3': 3, '4': 1, '5': 9, '10': 'pre'},
    {'1': 'features', '3': 4, '4': 3, '5': 9, '10': 'features'},
    {
      '1': 'backends',
      '3': 5,
      '4': 3,
      '5': 11,
      '6': '.wren.agent.v1.BackendAvailability',
      '10': 'backends'
    },
  ],
};

/// Descriptor for `VersionResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List versionResponseDescriptor = $convert.base64Decode(
    'Cg9WZXJzaW9uUmVzcG9uc2USGgoIcHJvdG9jb2wYASABKAVSCHByb3RvY29sEhgKB3ZlcnNpb2'
    '4YAiABKAlSB3ZlcnNpb24SEAoDcHJlGAMgASgJUgNwcmUSGgoIZmVhdHVyZXMYBCADKAlSCGZl'
    'YXR1cmVzEj4KCGJhY2tlbmRzGAUgAygLMiIud3Jlbi5hZ2VudC52MS5CYWNrZW5kQXZhaWxhYm'
    'lsaXR5UghiYWNrZW5kcw==');

@$core.Deprecated('Use listBackendsRequestDescriptor instead')
const ListBackendsRequest$json = {
  '1': 'ListBackendsRequest',
};

/// Descriptor for `ListBackendsRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List listBackendsRequestDescriptor =
    $convert.base64Decode('ChNMaXN0QmFja2VuZHNSZXF1ZXN0');

@$core.Deprecated('Use listBackendsResponseDescriptor instead')
const ListBackendsResponse$json = {
  '1': 'ListBackendsResponse',
  '2': [
    {
      '1': 'backends',
      '3': 1,
      '4': 3,
      '5': 11,
      '6': '.wren.agent.v1.BackendAvailability',
      '10': 'backends'
    },
  ],
};

/// Descriptor for `ListBackendsResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List listBackendsResponseDescriptor = $convert.base64Decode(
    'ChRMaXN0QmFja2VuZHNSZXNwb25zZRI+CghiYWNrZW5kcxgBIAMoCzIiLndyZW4uYWdlbnQudj'
    'EuQmFja2VuZEF2YWlsYWJpbGl0eVIIYmFja2VuZHM=');

@$core.Deprecated('Use backendAvailabilityDescriptor instead')
const BackendAvailability$json = {
  '1': 'BackendAvailability',
  '2': [
    {'1': 'id', '3': 1, '4': 1, '5': 9, '10': 'id'},
    {'1': 'name', '3': 2, '4': 1, '5': 9, '10': 'name'},
    {'1': 'available', '3': 3, '4': 1, '5': 8, '10': 'available'},
    {'1': 'path', '3': 4, '4': 1, '5': 9, '10': 'path'},
    {
      '1': 'capabilities',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.wren.agent.v1.BackendCapabilities',
      '10': 'capabilities'
    },
  ],
};

/// Descriptor for `BackendAvailability`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List backendAvailabilityDescriptor = $convert.base64Decode(
    'ChNCYWNrZW5kQXZhaWxhYmlsaXR5Eg4KAmlkGAEgASgJUgJpZBISCgRuYW1lGAIgASgJUgRuYW'
    '1lEhwKCWF2YWlsYWJsZRgDIAEoCFIJYXZhaWxhYmxlEhIKBHBhdGgYBCABKAlSBHBhdGgSRgoM'
    'Y2FwYWJpbGl0aWVzGAUgASgLMiIud3Jlbi5hZ2VudC52MS5CYWNrZW5kQ2FwYWJpbGl0aWVzUg'
    'xjYXBhYmlsaXRpZXM=');

@$core.Deprecated('Use backendCapabilitiesDescriptor instead')
const BackendCapabilities$json = {
  '1': 'BackendCapabilities',
  '2': [
    {'1': 'backend', '3': 1, '4': 1, '5': 9, '10': 'backend'},
    {'1': 'modes', '3': 2, '4': 3, '5': 9, '10': 'modes'},
    {'1': 'supports_bypass', '3': 3, '4': 1, '5': 8, '10': 'supportsBypass'},
    {
      '1': 'supports_ultracode',
      '3': 4,
      '4': 1,
      '5': 8,
      '10': 'supportsUltracode'
    },
    {'1': 'supports_effort', '3': 5, '4': 1, '5': 8, '10': 'supportsEffort'},
  ],
};

/// Descriptor for `BackendCapabilities`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List backendCapabilitiesDescriptor = $convert.base64Decode(
    'ChNCYWNrZW5kQ2FwYWJpbGl0aWVzEhgKB2JhY2tlbmQYASABKAlSB2JhY2tlbmQSFAoFbW9kZX'
    'MYAiADKAlSBW1vZGVzEicKD3N1cHBvcnRzX2J5cGFzcxgDIAEoCFIOc3VwcG9ydHNCeXBhc3MS'
    'LQoSc3VwcG9ydHNfdWx0cmFjb2RlGAQgASgIUhFzdXBwb3J0c1VsdHJhY29kZRInCg9zdXBwb3'
    'J0c19lZmZvcnQYBSABKAhSDnN1cHBvcnRzRWZmb3J0');

@$core.Deprecated('Use getWorkspacesRequestDescriptor instead')
const GetWorkspacesRequest$json = {
  '1': 'GetWorkspacesRequest',
  '2': [
    {'1': 'workspace_id', '3': 1, '4': 1, '5': 9, '10': 'workspaceId'},
  ],
};

/// Descriptor for `GetWorkspacesRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List getWorkspacesRequestDescriptor = $convert.base64Decode(
    'ChRHZXRXb3Jrc3BhY2VzUmVxdWVzdBIhCgx3b3Jrc3BhY2VfaWQYASABKAlSC3dvcmtzcGFjZU'
    'lk');

@$core.Deprecated('Use workspaceDocumentDescriptor instead')
const WorkspaceDocument$json = {
  '1': 'WorkspaceDocument',
  '2': [
    {'1': 'id', '3': 1, '4': 1, '5': 9, '10': 'id'},
    {'1': 'updated', '3': 2, '4': 1, '5': 9, '10': 'updated'},
    {'1': 'if_updated', '3': 3, '4': 1, '5': 9, '10': 'ifUpdated'},
    {'1': 'json_payload', '3': 4, '4': 1, '5': 12, '10': 'jsonPayload'},
  ],
};

/// Descriptor for `WorkspaceDocument`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List workspaceDocumentDescriptor = $convert.base64Decode(
    'ChFXb3Jrc3BhY2VEb2N1bWVudBIOCgJpZBgBIAEoCVICaWQSGAoHdXBkYXRlZBgCIAEoCVIHdX'
    'BkYXRlZBIdCgppZl91cGRhdGVkGAMgASgJUglpZlVwZGF0ZWQSIQoManNvbl9wYXlsb2FkGAQg'
    'ASgMUgtqc29uUGF5bG9hZA==');

@$core.Deprecated('Use workspacesPayloadDescriptor instead')
const WorkspacesPayload$json = {
  '1': 'WorkspacesPayload',
  '2': [
    {
      '1': 'workspaces',
      '3': 1,
      '4': 3,
      '5': 11,
      '6': '.wren.agent.v1.WorkspaceDocument',
      '10': 'workspaces'
    },
    {'1': 'prefs_json', '3': 2, '4': 1, '5': 12, '10': 'prefsJson'},
  ],
};

/// Descriptor for `WorkspacesPayload`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List workspacesPayloadDescriptor = $convert.base64Decode(
    'ChFXb3Jrc3BhY2VzUGF5bG9hZBJACgp3b3Jrc3BhY2VzGAEgAygLMiAud3Jlbi5hZ2VudC52MS'
    '5Xb3Jrc3BhY2VEb2N1bWVudFIKd29ya3NwYWNlcxIdCgpwcmVmc19qc29uGAIgASgMUglwcmVm'
    'c0pzb24=');

@$core.Deprecated('Use putWorkspacesResponseDescriptor instead')
const PutWorkspacesResponse$json = {
  '1': 'PutWorkspacesResponse',
  '2': [
    {
      '1': 'workspaces',
      '3': 1,
      '4': 3,
      '5': 11,
      '6': '.wren.agent.v1.WorkspaceDocument',
      '10': 'workspaces'
    },
    {'1': 'conflict', '3': 2, '4': 1, '5': 8, '10': 'conflict'},
    {'1': 'conflict_updated', '3': 3, '4': 1, '5': 9, '10': 'conflictUpdated'},
    {'1': 'error', '3': 4, '4': 1, '5': 9, '10': 'error'},
  ],
};

/// Descriptor for `PutWorkspacesResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List putWorkspacesResponseDescriptor = $convert.base64Decode(
    'ChVQdXRXb3Jrc3BhY2VzUmVzcG9uc2USQAoKd29ya3NwYWNlcxgBIAMoCzIgLndyZW4uYWdlbn'
    'QudjEuV29ya3NwYWNlRG9jdW1lbnRSCndvcmtzcGFjZXMSGgoIY29uZmxpY3QYAiABKAhSCGNv'
    'bmZsaWN0EikKEGNvbmZsaWN0X3VwZGF0ZWQYAyABKAlSD2NvbmZsaWN0VXBkYXRlZBIUCgVlcn'
    'JvchgEIAEoCVIFZXJyb3I=');

@$core.Deprecated('Use listTabsRequestDescriptor instead')
const ListTabsRequest$json = {
  '1': 'ListTabsRequest',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
  ],
};

/// Descriptor for `ListTabsRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List listTabsRequestDescriptor =
    $convert.base64Decode('Cg9MaXN0VGFic1JlcXVlc3QSDgoCd3MYASABKAlSAndz');

@$core.Deprecated('Use listTabsResponseDescriptor instead')
const ListTabsResponse$json = {
  '1': 'ListTabsResponse',
  '2': [
    {
      '1': 'tabs',
      '3': 1,
      '4': 3,
      '5': 11,
      '6': '.wren.agent.v1.TabInfo',
      '10': 'tabs'
    },
  ],
};

/// Descriptor for `ListTabsResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List listTabsResponseDescriptor = $convert.base64Decode(
    'ChBMaXN0VGFic1Jlc3BvbnNlEioKBHRhYnMYASADKAsyFi53cmVuLmFnZW50LnYxLlRhYkluZm'
    '9SBHRhYnM=');

@$core.Deprecated('Use tabInfoDescriptor instead')
const TabInfo$json = {
  '1': 'TabInfo',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'tab', '3': 2, '4': 1, '5': 9, '10': 'tab'},
    {'1': 'backend', '3': 3, '4': 1, '5': 9, '10': 'backend'},
    {'1': 'session', '3': 4, '4': 1, '5': 9, '10': 'session'},
    {'1': 'pid', '3': 5, '4': 1, '5': 5, '10': 'pid'},
    {'1': 'claude_pid', '3': 6, '4': 1, '5': 5, '10': 'claudePid'},
    {'1': 'alive', '3': 7, '4': 1, '5': 8, '10': 'alive'},
    {'1': 'state', '3': 8, '4': 1, '5': 9, '10': 'state'},
    {'1': 'idle_secs', '3': 9, '4': 1, '5': 3, '10': 'idleSecs'},
    {'1': 'idle_set', '3': 10, '4': 1, '5': 9, '10': 'idleSet'},
    {'1': 'bg', '3': 11, '4': 1, '5': 5, '10': 'bg'},
    {'1': 'cron', '3': 12, '4': 1, '5': 5, '10': 'cron'},
    {'1': 'next_run_ms', '3': 13, '4': 1, '5': 3, '10': 'nextRunMs'},
    {'1': 'sleep_at_ms', '3': 14, '4': 1, '5': 3, '10': 'sleepAtMs'},
    {'1': 'restart_pending', '3': 15, '4': 1, '5': 9, '10': 'restartPending'},
    {'1': 'turn', '3': 16, '4': 1, '5': 8, '9': 0, '10': 'turn', '17': true},
    {'1': 'asking', '3': 17, '4': 1, '5': 5, '10': 'asking'},
    {'1': 'jobs', '3': 18, '4': 1, '5': 5, '10': 'jobs'},
    {'1': 'claude_installed', '3': 19, '4': 1, '5': 9, '10': 'claudeInstalled'},
    {'1': 'limit', '3': 20, '4': 1, '5': 9, '10': 'limit'},
    {'1': 'limit_at_ms', '3': 21, '4': 1, '5': 3, '10': 'limitAtMs'},
    {'1': 'needs_reload', '3': 22, '4': 1, '5': 8, '10': 'needsReload'},
    {'1': 'cwd', '3': 23, '4': 1, '5': 9, '10': 'cwd'},
    {'1': 'name', '3': 24, '4': 1, '5': 9, '10': 'name'},
    {'1': 'started', '3': 25, '4': 1, '5': 9, '10': 'started'},
    {'1': 'exited', '3': 26, '4': 1, '5': 8, '10': 'exited'},
    {
      '1': 'exit_code',
      '3': 27,
      '4': 1,
      '5': 5,
      '9': 1,
      '10': 'exitCode',
      '17': true
    },
  ],
  '8': [
    {'1': '_turn'},
    {'1': '_exit_code'},
  ],
};

/// Descriptor for `TabInfo`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List tabInfoDescriptor = $convert.base64Decode(
    'CgdUYWJJbmZvEg4KAndzGAEgASgJUgJ3cxIQCgN0YWIYAiABKAlSA3RhYhIYCgdiYWNrZW5kGA'
    'MgASgJUgdiYWNrZW5kEhgKB3Nlc3Npb24YBCABKAlSB3Nlc3Npb24SEAoDcGlkGAUgASgFUgNw'
    'aWQSHQoKY2xhdWRlX3BpZBgGIAEoBVIJY2xhdWRlUGlkEhQKBWFsaXZlGAcgASgIUgVhbGl2ZR'
    'IUCgVzdGF0ZRgIIAEoCVIFc3RhdGUSGwoJaWRsZV9zZWNzGAkgASgDUghpZGxlU2VjcxIZCghp'
    'ZGxlX3NldBgKIAEoCVIHaWRsZVNldBIOCgJiZxgLIAEoBVICYmcSEgoEY3JvbhgMIAEoBVIEY3'
    'JvbhIeCgtuZXh0X3J1bl9tcxgNIAEoA1IJbmV4dFJ1bk1zEh4KC3NsZWVwX2F0X21zGA4gASgD'
    'UglzbGVlcEF0TXMSJwoPcmVzdGFydF9wZW5kaW5nGA8gASgJUg5yZXN0YXJ0UGVuZGluZxIXCg'
    'R0dXJuGBAgASgISABSBHR1cm6IAQESFgoGYXNraW5nGBEgASgFUgZhc2tpbmcSEgoEam9icxgS'
    'IAEoBVIEam9icxIpChBjbGF1ZGVfaW5zdGFsbGVkGBMgASgJUg9jbGF1ZGVJbnN0YWxsZWQSFA'
    'oFbGltaXQYFCABKAlSBWxpbWl0Eh4KC2xpbWl0X2F0X21zGBUgASgDUglsaW1pdEF0TXMSIQoM'
    'bmVlZHNfcmVsb2FkGBYgASgIUgtuZWVkc1JlbG9hZBIQCgNjd2QYFyABKAlSA2N3ZBISCgRuYW'
    '1lGBggASgJUgRuYW1lEhgKB3N0YXJ0ZWQYGSABKAlSB3N0YXJ0ZWQSFgoGZXhpdGVkGBogASgI'
    'UgZleGl0ZWQSIAoJZXhpdF9jb2RlGBsgASgFSAFSCGV4aXRDb2RliAEBQgcKBV90dXJuQgwKCl'
    '9leGl0X2NvZGU=');

@$core.Deprecated('Use startTabRequestDescriptor instead')
const StartTabRequest$json = {
  '1': 'StartTabRequest',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'tab', '3': 2, '4': 1, '5': 9, '10': 'tab'},
    {'1': 'cwd', '3': 3, '4': 1, '5': 9, '10': 'cwd'},
    {'1': 'name', '3': 4, '4': 1, '5': 9, '10': 'name'},
    {'1': 'model', '3': 5, '4': 1, '5': 9, '10': 'model'},
    {'1': 'permission_mode', '3': 6, '4': 1, '5': 9, '10': 'permissionMode'},
    {'1': 'backend', '3': 7, '4': 1, '5': 9, '10': 'backend'},
    {'1': 'resume', '3': 8, '4': 1, '5': 9, '10': 'resume'},
    {'1': 'idle', '3': 9, '4': 1, '5': 9, '10': 'idle'},
    {'1': 'via', '3': 10, '4': 1, '5': 9, '10': 'via'},
    {'1': 'extra_args', '3': 11, '4': 3, '5': 9, '10': 'extraArgs'},
  ],
};

/// Descriptor for `StartTabRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List startTabRequestDescriptor = $convert.base64Decode(
    'Cg9TdGFydFRhYlJlcXVlc3QSDgoCd3MYASABKAlSAndzEhAKA3RhYhgCIAEoCVIDdGFiEhAKA2'
    'N3ZBgDIAEoCVIDY3dkEhIKBG5hbWUYBCABKAlSBG5hbWUSFAoFbW9kZWwYBSABKAlSBW1vZGVs'
    'EicKD3Blcm1pc3Npb25fbW9kZRgGIAEoCVIOcGVybWlzc2lvbk1vZGUSGAoHYmFja2VuZBgHIA'
    'EoCVIHYmFja2VuZBIWCgZyZXN1bWUYCCABKAlSBnJlc3VtZRISCgRpZGxlGAkgASgJUgRpZGxl'
    'EhAKA3ZpYRgKIAEoCVIDdmlhEh0KCmV4dHJhX2FyZ3MYCyADKAlSCWV4dHJhQXJncw==');

@$core.Deprecated('Use startTabResponseDescriptor instead')
const StartTabResponse$json = {
  '1': 'StartTabResponse',
  '2': [
    {'1': 'agent', '3': 1, '4': 1, '5': 9, '10': 'agent'},
    {'1': 'session', '3': 2, '4': 1, '5': 9, '10': 'session'},
    {'1': 'backend', '3': 3, '4': 1, '5': 9, '10': 'backend'},
    {'1': 'pid', '3': 4, '4': 1, '5': 5, '10': 'pid'},
    {'1': 'was_running', '3': 5, '4': 1, '5': 8, '10': 'wasRunning'},
    {'1': 'state', '3': 6, '4': 1, '5': 9, '10': 'state'},
  ],
};

/// Descriptor for `StartTabResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List startTabResponseDescriptor = $convert.base64Decode(
    'ChBTdGFydFRhYlJlc3BvbnNlEhQKBWFnZW50GAEgASgJUgVhZ2VudBIYCgdzZXNzaW9uGAIgAS'
    'gJUgdzZXNzaW9uEhgKB2JhY2tlbmQYAyABKAlSB2JhY2tlbmQSEAoDcGlkGAQgASgFUgNwaWQS'
    'HwoLd2FzX3J1bm5pbmcYBSABKAhSCndhc1J1bm5pbmcSFAoFc3RhdGUYBiABKAlSBXN0YXRl');

@$core.Deprecated('Use stopTabRequestDescriptor instead')
const StopTabRequest$json = {
  '1': 'StopTabRequest',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'tab', '3': 2, '4': 1, '5': 9, '10': 'tab'},
    {'1': 'reload', '3': 3, '4': 1, '5': 8, '10': 'reload'},
    {'1': 'if_idle', '3': 4, '4': 1, '5': 8, '10': 'ifIdle'},
  ],
};

/// Descriptor for `StopTabRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List stopTabRequestDescriptor = $convert.base64Decode(
    'Cg5TdG9wVGFiUmVxdWVzdBIOCgJ3cxgBIAEoCVICd3MSEAoDdGFiGAIgASgJUgN0YWISFgoGcm'
    'Vsb2FkGAMgASgIUgZyZWxvYWQSFwoHaWZfaWRsZRgEIAEoCFIGaWZJZGxl');

@$core.Deprecated('Use stopTabResponseDescriptor instead')
const StopTabResponse$json = {
  '1': 'StopTabResponse',
  '2': [
    {'1': 'stopped', '3': 1, '4': 1, '5': 8, '10': 'stopped'},
    {'1': 'was_alive', '3': 2, '4': 1, '5': 8, '10': 'wasAlive'},
    {'1': 'busy', '3': 3, '4': 1, '5': 8, '10': 'busy'},
    {'1': 'error', '3': 4, '4': 1, '5': 9, '10': 'error'},
  ],
};

/// Descriptor for `StopTabResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List stopTabResponseDescriptor = $convert.base64Decode(
    'Cg9TdG9wVGFiUmVzcG9uc2USGAoHc3RvcHBlZBgBIAEoCFIHc3RvcHBlZBIbCgl3YXNfYWxpdm'
    'UYAiABKAhSCHdhc0FsaXZlEhIKBGJ1c3kYAyABKAhSBGJ1c3kSFAoFZXJyb3IYBCABKAlSBWVy'
    'cm9y');

@$core.Deprecated('Use switchBackendRequestDescriptor instead')
const SwitchBackendRequest$json = {
  '1': 'SwitchBackendRequest',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'tab', '3': 2, '4': 1, '5': 9, '10': 'tab'},
    {'1': 'target_backend', '3': 3, '4': 1, '5': 9, '10': 'targetBackend'},
    {'1': 'force', '3': 4, '4': 1, '5': 8, '10': 'force'},
    {'1': 'request_id', '3': 5, '4': 1, '5': 9, '10': 'requestId'},
    {'1': 'device_label', '3': 6, '4': 1, '5': 9, '10': 'deviceLabel'},
  ],
};

/// Descriptor for `SwitchBackendRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List switchBackendRequestDescriptor = $convert.base64Decode(
    'ChRTd2l0Y2hCYWNrZW5kUmVxdWVzdBIOCgJ3cxgBIAEoCVICd3MSEAoDdGFiGAIgASgJUgN0YW'
    'ISJQoOdGFyZ2V0X2JhY2tlbmQYAyABKAlSDXRhcmdldEJhY2tlbmQSFAoFZm9yY2UYBCABKAhS'
    'BWZvcmNlEh0KCnJlcXVlc3RfaWQYBSABKAlSCXJlcXVlc3RJZBIhCgxkZXZpY2VfbGFiZWwYBi'
    'ABKAlSC2RldmljZUxhYmVs');

@$core.Deprecated('Use switchBackendResponseDescriptor instead')
const SwitchBackendResponse$json = {
  '1': 'SwitchBackendResponse',
  '2': [
    {'1': 'switched', '3': 1, '4': 1, '5': 8, '10': 'switched'},
    {'1': 'from_backend', '3': 2, '4': 1, '5': 9, '10': 'fromBackend'},
    {'1': 'to_backend', '3': 3, '4': 1, '5': 9, '10': 'toBackend'},
    {'1': 'notice', '3': 4, '4': 1, '5': 9, '10': 'notice'},
    {
      '1': 'capabilities',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.wren.agent.v1.BackendCapabilities',
      '10': 'capabilities'
    },
    {'1': 'model', '3': 6, '4': 1, '5': 9, '10': 'model'},
    {'1': 'permission_mode', '3': 7, '4': 1, '5': 9, '10': 'permissionMode'},
    {'1': 'effort', '3': 8, '4': 1, '5': 9, '10': 'effort'},
    {'1': 'error', '3': 9, '4': 1, '5': 9, '10': 'error'},
  ],
};

/// Descriptor for `SwitchBackendResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List switchBackendResponseDescriptor = $convert.base64Decode(
    'ChVTd2l0Y2hCYWNrZW5kUmVzcG9uc2USGgoIc3dpdGNoZWQYASABKAhSCHN3aXRjaGVkEiEKDG'
    'Zyb21fYmFja2VuZBgCIAEoCVILZnJvbUJhY2tlbmQSHQoKdG9fYmFja2VuZBgDIAEoCVIJdG9C'
    'YWNrZW5kEhYKBm5vdGljZRgEIAEoCVIGbm90aWNlEkYKDGNhcGFiaWxpdGllcxgFIAEoCzIiLn'
    'dyZW4uYWdlbnQudjEuQmFja2VuZENhcGFiaWxpdGllc1IMY2FwYWJpbGl0aWVzEhQKBW1vZGVs'
    'GAYgASgJUgVtb2RlbBInCg9wZXJtaXNzaW9uX21vZGUYByABKAlSDnBlcm1pc3Npb25Nb2RlEh'
    'YKBmVmZm9ydBgIIAEoCVIGZWZmb3J0EhQKBWVycm9yGAkgASgJUgVlcnJvcg==');

@$core.Deprecated('Use attachClientMessageDescriptor instead')
const AttachClientMessage$json = {
  '1': 'AttachClientMessage',
  '2': [
    {
      '1': 'hello',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.wren.agent.v1.AttachHello',
      '9': 0,
      '10': 'hello'
    },
    {'1': 'raw_json', '3': 2, '4': 1, '5': 12, '9': 0, '10': 'rawJson'},
    {
      '1': 'control',
      '3': 3,
      '4': 1,
      '5': 11,
      '6': '.wren.agent.v1.AttachControl',
      '9': 0,
      '10': 'control'
    },
    {
      '1': 'permission_response',
      '3': 4,
      '4': 1,
      '5': 11,
      '6': '.wren.agent.v1.AttachPermissionResponse',
      '9': 0,
      '10': 'permissionResponse'
    },
    {
      '1': 'ping',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.wren.agent.v1.AttachPing',
      '9': 0,
      '10': 'ping'
    },
  ],
  '8': [
    {'1': 'payload'},
  ],
};

/// Descriptor for `AttachClientMessage`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List attachClientMessageDescriptor = $convert.base64Decode(
    'ChNBdHRhY2hDbGllbnRNZXNzYWdlEjIKBWhlbGxvGAEgASgLMhoud3Jlbi5hZ2VudC52MS5BdH'
    'RhY2hIZWxsb0gAUgVoZWxsbxIbCghyYXdfanNvbhgCIAEoDEgAUgdyYXdKc29uEjgKB2NvbnRy'
    'b2wYAyABKAsyHC53cmVuLmFnZW50LnYxLkF0dGFjaENvbnRyb2xIAFIHY29udHJvbBJaChNwZX'
    'JtaXNzaW9uX3Jlc3BvbnNlGAQgASgLMicud3Jlbi5hZ2VudC52MS5BdHRhY2hQZXJtaXNzaW9u'
    'UmVzcG9uc2VIAFIScGVybWlzc2lvblJlc3BvbnNlEi8KBHBpbmcYBSABKAsyGS53cmVuLmFnZW'
    '50LnYxLkF0dGFjaFBpbmdIAFIEcGluZ0IJCgdwYXlsb2Fk');

@$core.Deprecated('Use attachHelloDescriptor instead')
const AttachHello$json = {
  '1': 'AttachHello',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'tab', '3': 2, '4': 1, '5': 9, '10': 'tab'},
    {'1': 'from_seq', '3': 3, '4': 1, '5': 4, '10': 'fromSeq'},
    {'1': 'tail_bytes', '3': 4, '4': 1, '5': 3, '10': 'tailBytes'},
    {'1': 'device_label', '3': 5, '4': 1, '5': 9, '10': 'deviceLabel'},
    {'1': 'protocol', '3': 6, '4': 1, '5': 5, '10': 'protocol'},
  ],
};

/// Descriptor for `AttachHello`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List attachHelloDescriptor = $convert.base64Decode(
    'CgtBdHRhY2hIZWxsbxIOCgJ3cxgBIAEoCVICd3MSEAoDdGFiGAIgASgJUgN0YWISGQoIZnJvbV'
    '9zZXEYAyABKARSB2Zyb21TZXESHQoKdGFpbF9ieXRlcxgEIAEoA1IJdGFpbEJ5dGVzEiEKDGRl'
    'dmljZV9sYWJlbBgFIAEoCVILZGV2aWNlTGFiZWwSGgoIcHJvdG9jb2wYBiABKAVSCHByb3RvY2'
    '9s');

@$core.Deprecated('Use attachControlDescriptor instead')
const AttachControl$json = {
  '1': 'AttachControl',
  '2': [
    {'1': 'request_id', '3': 1, '4': 1, '5': 9, '10': 'requestId'},
    {'1': 'subtype', '3': 2, '4': 1, '5': 9, '10': 'subtype'},
    {'1': 'model', '3': 3, '4': 1, '5': 9, '10': 'model'},
    {'1': 'permission_mode', '3': 4, '4': 1, '5': 9, '10': 'permissionMode'},
    {'1': 'effort', '3': 5, '4': 1, '5': 9, '10': 'effort'},
    {'1': 'send_now', '3': 6, '4': 1, '5': 8, '10': 'sendNow'},
    {'1': 'message_uuid', '3': 7, '4': 1, '5': 9, '10': 'messageUuid'},
    {'1': 'params_json', '3': 8, '4': 1, '5': 12, '10': 'paramsJson'},
  ],
};

/// Descriptor for `AttachControl`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List attachControlDescriptor = $convert.base64Decode(
    'Cg1BdHRhY2hDb250cm9sEh0KCnJlcXVlc3RfaWQYASABKAlSCXJlcXVlc3RJZBIYCgdzdWJ0eX'
    'BlGAIgASgJUgdzdWJ0eXBlEhQKBW1vZGVsGAMgASgJUgVtb2RlbBInCg9wZXJtaXNzaW9uX21v'
    'ZGUYBCABKAlSDnBlcm1pc3Npb25Nb2RlEhYKBmVmZm9ydBgFIAEoCVIGZWZmb3J0EhkKCHNlbm'
    'Rfbm93GAYgASgIUgdzZW5kTm93EiEKDG1lc3NhZ2VfdXVpZBgHIAEoCVILbWVzc2FnZVV1aWQS'
    'HwoLcGFyYW1zX2pzb24YCCABKAxSCnBhcmFtc0pzb24=');

@$core.Deprecated('Use attachPermissionResponseDescriptor instead')
const AttachPermissionResponse$json = {
  '1': 'AttachPermissionResponse',
  '2': [
    {'1': 'request_id', '3': 1, '4': 1, '5': 9, '10': 'requestId'},
    {'1': 'allow', '3': 2, '4': 1, '5': 8, '10': 'allow'},
    {'1': 'behavior', '3': 3, '4': 1, '5': 9, '10': 'behavior'},
    {'1': 'message', '3': 4, '4': 1, '5': 9, '10': 'message'},
    {
      '1': 'updated_input_json',
      '3': 5,
      '4': 1,
      '5': 12,
      '10': 'updatedInputJson'
    },
    {
      '1': 'updated_permissions_json',
      '3': 6,
      '4': 1,
      '5': 12,
      '10': 'updatedPermissionsJson'
    },
  ],
};

/// Descriptor for `AttachPermissionResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List attachPermissionResponseDescriptor = $convert.base64Decode(
    'ChhBdHRhY2hQZXJtaXNzaW9uUmVzcG9uc2USHQoKcmVxdWVzdF9pZBgBIAEoCVIJcmVxdWVzdE'
    'lkEhQKBWFsbG93GAIgASgIUgVhbGxvdxIaCghiZWhhdmlvchgDIAEoCVIIYmVoYXZpb3ISGAoH'
    'bWVzc2FnZRgEIAEoCVIHbWVzc2FnZRIsChJ1cGRhdGVkX2lucHV0X2pzb24YBSABKAxSEHVwZG'
    'F0ZWRJbnB1dEpzb24SOAoYdXBkYXRlZF9wZXJtaXNzaW9uc19qc29uGAYgASgMUhZ1cGRhdGVk'
    'UGVybWlzc2lvbnNKc29u');

@$core.Deprecated('Use attachPingDescriptor instead')
const AttachPing$json = {
  '1': 'AttachPing',
  '2': [
    {'1': 'timestamp_ms', '3': 1, '4': 1, '5': 3, '10': 'timestampMs'},
  ],
};

/// Descriptor for `AttachPing`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List attachPingDescriptor = $convert.base64Decode(
    'CgpBdHRhY2hQaW5nEiEKDHRpbWVzdGFtcF9tcxgBIAEoA1ILdGltZXN0YW1wTXM=');

@$core.Deprecated('Use attachServerMessageDescriptor instead')
const AttachServerMessage$json = {
  '1': 'AttachServerMessage',
  '2': [
    {'1': 'seq', '3': 1, '4': 1, '5': 4, '10': 'seq'},
    {'1': 'timestamp_ms', '3': 2, '4': 1, '5': 3, '10': 'timestampMs'},
    {'1': 'raw_json', '3': 3, '4': 1, '5': 12, '9': 0, '10': 'rawJson'},
    {
      '1': 'relay_event',
      '3': 4,
      '4': 1,
      '5': 11,
      '6': '.wren.agent.v1.RelayEvent',
      '9': 0,
      '10': 'relayEvent'
    },
    {
      '1': 'pong',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.wren.agent.v1.AttachPong',
      '9': 0,
      '10': 'pong'
    },
  ],
  '8': [
    {'1': 'payload'},
  ],
};

/// Descriptor for `AttachServerMessage`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List attachServerMessageDescriptor = $convert.base64Decode(
    'ChNBdHRhY2hTZXJ2ZXJNZXNzYWdlEhAKA3NlcRgBIAEoBFIDc2VxEiEKDHRpbWVzdGFtcF9tcx'
    'gCIAEoA1ILdGltZXN0YW1wTXMSGwoIcmF3X2pzb24YAyABKAxIAFIHcmF3SnNvbhI8CgtyZWxh'
    'eV9ldmVudBgEIAEoCzIZLndyZW4uYWdlbnQudjEuUmVsYXlFdmVudEgAUgpyZWxheUV2ZW50Ei'
    '8KBHBvbmcYBSABKAsyGS53cmVuLmFnZW50LnYxLkF0dGFjaFBvbmdIAFIEcG9uZ0IJCgdwYXls'
    'b2Fk');

@$core.Deprecated('Use relayEventDescriptor instead')
const RelayEvent$json = {
  '1': 'RelayEvent',
  '2': [
    {'1': 'relay_type', '3': 1, '4': 1, '5': 9, '10': 'relayType'},
    {'1': 'backend', '3': 2, '4': 1, '5': 9, '10': 'backend'},
    {'1': 'reason', '3': 3, '4': 1, '5': 9, '10': 'reason'},
    {'1': 'request_id', '3': 4, '4': 1, '5': 9, '10': 'requestId'},
    {
      '1': 'capabilities',
      '3': 5,
      '4': 1,
      '5': 11,
      '6': '.wren.agent.v1.BackendCapabilities',
      '10': 'capabilities'
    },
    {'1': 'detail_json', '3': 6, '4': 1, '5': 12, '10': 'detailJson'},
  ],
};

/// Descriptor for `RelayEvent`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List relayEventDescriptor = $convert.base64Decode(
    'CgpSZWxheUV2ZW50Eh0KCnJlbGF5X3R5cGUYASABKAlSCXJlbGF5VHlwZRIYCgdiYWNrZW5kGA'
    'IgASgJUgdiYWNrZW5kEhYKBnJlYXNvbhgDIAEoCVIGcmVhc29uEh0KCnJlcXVlc3RfaWQYBCAB'
    'KAlSCXJlcXVlc3RJZBJGCgxjYXBhYmlsaXRpZXMYBSABKAsyIi53cmVuLmFnZW50LnYxLkJhY2'
    'tlbmRDYXBhYmlsaXRpZXNSDGNhcGFiaWxpdGllcxIfCgtkZXRhaWxfanNvbhgGIAEoDFIKZGV0'
    'YWlsSnNvbg==');

@$core.Deprecated('Use attachPongDescriptor instead')
const AttachPong$json = {
  '1': 'AttachPong',
  '2': [
    {'1': 'timestamp_ms', '3': 1, '4': 1, '5': 3, '10': 'timestampMs'},
  ],
};

/// Descriptor for `AttachPong`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List attachPongDescriptor = $convert.base64Decode(
    'CgpBdHRhY2hQb25nEiEKDHRpbWVzdGFtcF9tcxgBIAEoA1ILdGltZXN0YW1wTXM=');

@$core.Deprecated('Use getHistoryRequestDescriptor instead')
const GetHistoryRequest$json = {
  '1': 'GetHistoryRequest',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'tab', '3': 2, '4': 1, '5': 9, '10': 'tab'},
    {'1': 'session', '3': 3, '4': 1, '5': 9, '10': 'session'},
    {'1': 'verb', '3': 4, '4': 1, '5': 9, '10': 'verb'},
    {'1': 'tail', '3': 5, '4': 1, '5': 5, '10': 'tail'},
    {'1': 'limit', '3': 6, '4': 1, '5': 5, '10': 'limit'},
    {'1': 'before_id', '3': 7, '4': 1, '5': 9, '10': 'beforeId'},
    {'1': 'after_id', '3': 8, '4': 1, '5': 9, '10': 'afterId'},
    {'1': 'jump_id', '3': 9, '4': 1, '5': 9, '10': 'jumpId'},
    {'1': 'around', '3': 10, '4': 1, '5': 5, '10': 'around'},
  ],
};

/// Descriptor for `GetHistoryRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List getHistoryRequestDescriptor = $convert.base64Decode(
    'ChFHZXRIaXN0b3J5UmVxdWVzdBIOCgJ3cxgBIAEoCVICd3MSEAoDdGFiGAIgASgJUgN0YWISGA'
    'oHc2Vzc2lvbhgDIAEoCVIHc2Vzc2lvbhISCgR2ZXJiGAQgASgJUgR2ZXJiEhIKBHRhaWwYBSAB'
    'KAVSBHRhaWwSFAoFbGltaXQYBiABKAVSBWxpbWl0EhsKCWJlZm9yZV9pZBgHIAEoCVIIYmVmb3'
    'JlSWQSGQoIYWZ0ZXJfaWQYCCABKAlSB2FmdGVySWQSFwoHanVtcF9pZBgJIAEoCVIGanVtcElk'
    'EhYKBmFyb3VuZBgKIAEoBVIGYXJvdW5k');

@$core.Deprecated('Use getHistoryResponseDescriptor instead')
const GetHistoryResponse$json = {
  '1': 'GetHistoryResponse',
  '2': [
    {'1': 'session', '3': 1, '4': 1, '5': 9, '10': 'session'},
    {'1': 'generation', '3': 2, '4': 1, '5': 4, '10': 'generation'},
    {'1': 'has_more_before', '3': 3, '4': 1, '5': 8, '10': 'hasMoreBefore'},
    {'1': 'has_more_after', '3': 4, '4': 1, '5': 8, '10': 'hasMoreAfter'},
    {'1': 'entries_json', '3': 5, '4': 3, '5': 12, '10': 'entriesJson'},
    {'1': 'meta_json', '3': 6, '4': 1, '5': 12, '10': 'metaJson'},
  ],
};

/// Descriptor for `GetHistoryResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List getHistoryResponseDescriptor = $convert.base64Decode(
    'ChJHZXRIaXN0b3J5UmVzcG9uc2USGAoHc2Vzc2lvbhgBIAEoCVIHc2Vzc2lvbhIeCgpnZW5lcm'
    'F0aW9uGAIgASgEUgpnZW5lcmF0aW9uEiYKD2hhc19tb3JlX2JlZm9yZRgDIAEoCFINaGFzTW9y'
    'ZUJlZm9yZRIkCg5oYXNfbW9yZV9hZnRlchgEIAEoCFIMaGFzTW9yZUFmdGVyEiEKDGVudHJpZX'
    'NfanNvbhgFIAMoDFILZW50cmllc0pzb24SGwoJbWV0YV9qc29uGAYgASgMUghtZXRhSnNvbg==');

@$core.Deprecated('Use searchRequestDescriptor instead')
const SearchRequest$json = {
  '1': 'SearchRequest',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'query', '3': 2, '4': 1, '5': 9, '10': 'query'},
    {'1': 'limit', '3': 3, '4': 1, '5': 5, '10': 'limit'},
  ],
};

/// Descriptor for `SearchRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List searchRequestDescriptor = $convert.base64Decode(
    'Cg1TZWFyY2hSZXF1ZXN0Eg4KAndzGAEgASgJUgJ3cxIUCgVxdWVyeRgCIAEoCVIFcXVlcnkSFA'
    'oFbGltaXQYAyABKAVSBWxpbWl0');

@$core.Deprecated('Use matchSpanDescriptor instead')
const MatchSpan$json = {
  '1': 'MatchSpan',
  '2': [
    {'1': 'start', '3': 1, '4': 1, '5': 5, '10': 'start'},
    {'1': 'end', '3': 2, '4': 1, '5': 5, '10': 'end'},
  ],
};

/// Descriptor for `MatchSpan`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List matchSpanDescriptor = $convert.base64Decode(
    'CglNYXRjaFNwYW4SFAoFc3RhcnQYASABKAVSBXN0YXJ0EhAKA2VuZBgCIAEoBVIDZW5k');

@$core.Deprecated('Use searchHitDescriptor instead')
const SearchHit$json = {
  '1': 'SearchHit',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'ws_name', '3': 2, '4': 1, '5': 9, '10': 'wsName'},
    {'1': 'project', '3': 3, '4': 1, '5': 9, '10': 'project'},
    {'1': 'project_name', '3': 4, '4': 1, '5': 9, '10': 'projectName'},
    {'1': 'tab', '3': 5, '4': 1, '5': 9, '10': 'tab'},
    {'1': 'tab_name', '3': 6, '4': 1, '5': 9, '10': 'tabName'},
    {'1': 'session', '3': 7, '4': 1, '5': 9, '10': 'session'},
    {'1': 'model', '3': 8, '4': 1, '5': 9, '10': 'model'},
    {'1': 'path', '3': 9, '4': 1, '5': 9, '10': 'path'},
    {'1': 'uuid', '3': 10, '4': 1, '5': 9, '10': 'uuid'},
    {'1': 'role', '3': 11, '4': 1, '5': 9, '10': 'role'},
    {'1': 'time', '3': 12, '4': 1, '5': 9, '10': 'time'},
    {'1': 'snippet', '3': 13, '4': 1, '5': 9, '10': 'snippet'},
    {
      '1': 'matches',
      '3': 14,
      '4': 3,
      '5': 11,
      '6': '.wren.agent.v1.MatchSpan',
      '10': 'matches'
    },
  ],
};

/// Descriptor for `SearchHit`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List searchHitDescriptor = $convert.base64Decode(
    'CglTZWFyY2hIaXQSDgoCd3MYASABKAlSAndzEhcKB3dzX25hbWUYAiABKAlSBndzTmFtZRIYCg'
    'dwcm9qZWN0GAMgASgJUgdwcm9qZWN0EiEKDHByb2plY3RfbmFtZRgEIAEoCVILcHJvamVjdE5h'
    'bWUSEAoDdGFiGAUgASgJUgN0YWISGQoIdGFiX25hbWUYBiABKAlSB3RhYk5hbWUSGAoHc2Vzc2'
    'lvbhgHIAEoCVIHc2Vzc2lvbhIUCgVtb2RlbBgIIAEoCVIFbW9kZWwSEgoEcGF0aBgJIAEoCVIE'
    'cGF0aBISCgR1dWlkGAogASgJUgR1dWlkEhIKBHJvbGUYCyABKAlSBHJvbGUSEgoEdGltZRgMIA'
    'EoCVIEdGltZRIYCgdzbmlwcGV0GA0gASgJUgdzbmlwcGV0EjIKB21hdGNoZXMYDiADKAsyGC53'
    'cmVuLmFnZW50LnYxLk1hdGNoU3BhblIHbWF0Y2hlcw==');

@$core.Deprecated('Use searchResponseDescriptor instead')
const SearchResponse$json = {
  '1': 'SearchResponse',
  '2': [
    {
      '1': 'hits',
      '3': 1,
      '4': 3,
      '5': 11,
      '6': '.wren.agent.v1.SearchHit',
      '10': 'hits'
    },
    {'1': 'scanned', '3': 2, '4': 1, '5': 5, '10': 'scanned'},
    {'1': 'indexed', '3': 3, '4': 1, '5': 5, '10': 'indexed'},
    {'1': 'truncated', '3': 4, '4': 1, '5': 8, '10': 'truncated'},
  ],
};

/// Descriptor for `SearchResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List searchResponseDescriptor = $convert.base64Decode(
    'Cg5TZWFyY2hSZXNwb25zZRIsCgRoaXRzGAEgAygLMhgud3Jlbi5hZ2VudC52MS5TZWFyY2hIaX'
    'RSBGhpdHMSGAoHc2Nhbm5lZBgCIAEoBVIHc2Nhbm5lZBIYCgdpbmRleGVkGAMgASgFUgdpbmRl'
    'eGVkEhwKCXRydW5jYXRlZBgEIAEoCFIJdHJ1bmNhdGVk');

@$core.Deprecated('Use listPromptsRequestDescriptor instead')
const ListPromptsRequest$json = {
  '1': 'ListPromptsRequest',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'tab', '3': 2, '4': 1, '5': 9, '10': 'tab'},
  ],
};

/// Descriptor for `ListPromptsRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List listPromptsRequestDescriptor = $convert.base64Decode(
    'ChJMaXN0UHJvbXB0c1JlcXVlc3QSDgoCd3MYASABKAlSAndzEhAKA3RhYhgCIAEoCVIDdGFi');

@$core.Deprecated('Use listPromptsResponseDescriptor instead')
const ListPromptsResponse$json = {
  '1': 'ListPromptsResponse',
  '2': [
    {'1': 'prompts', '3': 1, '4': 3, '5': 9, '10': 'prompts'},
  ],
};

/// Descriptor for `ListPromptsResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List listPromptsResponseDescriptor =
    $convert.base64Decode(
        'ChNMaXN0UHJvbXB0c1Jlc3BvbnNlEhgKB3Byb21wdHMYASADKAlSB3Byb21wdHM=');

@$core.Deprecated('Use outboxItemDescriptor instead')
const OutboxItem$json = {
  '1': 'OutboxItem',
  '2': [
    {'1': 'id', '3': 1, '4': 1, '5': 9, '10': 'id'},
    {'1': 'ws', '3': 2, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'tab', '3': 3, '4': 1, '5': 9, '10': 'tab'},
    {'1': 'text', '3': 4, '4': 1, '5': 9, '10': 'text'},
    {'1': 'device_label', '3': 5, '4': 1, '5': 9, '10': 'deviceLabel'},
    {'1': 'created_at_ms', '3': 6, '4': 1, '5': 3, '10': 'createdAtMs'},
    {'1': 'updated_at_ms', '3': 7, '4': 1, '5': 3, '10': 'updatedAtMs'},
    {'1': 'attachments_json', '3': 8, '4': 1, '5': 12, '10': 'attachmentsJson'},
  ],
};

/// Descriptor for `OutboxItem`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List outboxItemDescriptor = $convert.base64Decode(
    'CgpPdXRib3hJdGVtEg4KAmlkGAEgASgJUgJpZBIOCgJ3cxgCIAEoCVICd3MSEAoDdGFiGAMgAS'
    'gJUgN0YWISEgoEdGV4dBgEIAEoCVIEdGV4dBIhCgxkZXZpY2VfbGFiZWwYBSABKAlSC2Rldmlj'
    'ZUxhYmVsEiIKDWNyZWF0ZWRfYXRfbXMYBiABKANSC2NyZWF0ZWRBdE1zEiIKDXVwZGF0ZWRfYX'
    'RfbXMYByABKANSC3VwZGF0ZWRBdE1zEikKEGF0dGFjaG1lbnRzX2pzb24YCCABKAxSD2F0dGFj'
    'aG1lbnRzSnNvbg==');

@$core.Deprecated('Use outboxListRequestDescriptor instead')
const OutboxListRequest$json = {
  '1': 'OutboxListRequest',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'tab', '3': 2, '4': 1, '5': 9, '10': 'tab'},
  ],
};

/// Descriptor for `OutboxListRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List outboxListRequestDescriptor = $convert.base64Decode(
    'ChFPdXRib3hMaXN0UmVxdWVzdBIOCgJ3cxgBIAEoCVICd3MSEAoDdGFiGAIgASgJUgN0YWI=');

@$core.Deprecated('Use outboxListResponseDescriptor instead')
const OutboxListResponse$json = {
  '1': 'OutboxListResponse',
  '2': [
    {
      '1': 'items',
      '3': 1,
      '4': 3,
      '5': 11,
      '6': '.wren.agent.v1.OutboxItem',
      '10': 'items'
    },
  ],
};

/// Descriptor for `OutboxListResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List outboxListResponseDescriptor = $convert.base64Decode(
    'ChJPdXRib3hMaXN0UmVzcG9uc2USLwoFaXRlbXMYASADKAsyGS53cmVuLmFnZW50LnYxLk91dG'
    'JveEl0ZW1SBWl0ZW1z');

@$core.Deprecated('Use outboxAddRequestDescriptor instead')
const OutboxAddRequest$json = {
  '1': 'OutboxAddRequest',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'tab', '3': 2, '4': 1, '5': 9, '10': 'tab'},
    {'1': 'text', '3': 3, '4': 1, '5': 9, '10': 'text'},
    {'1': 'device_label', '3': 4, '4': 1, '5': 9, '10': 'deviceLabel'},
    {'1': 'attachments_json', '3': 5, '4': 1, '5': 12, '10': 'attachmentsJson'},
  ],
};

/// Descriptor for `OutboxAddRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List outboxAddRequestDescriptor = $convert.base64Decode(
    'ChBPdXRib3hBZGRSZXF1ZXN0Eg4KAndzGAEgASgJUgJ3cxIQCgN0YWIYAiABKAlSA3RhYhISCg'
    'R0ZXh0GAMgASgJUgR0ZXh0EiEKDGRldmljZV9sYWJlbBgEIAEoCVILZGV2aWNlTGFiZWwSKQoQ'
    'YXR0YWNobWVudHNfanNvbhgFIAEoDFIPYXR0YWNobWVudHNKc29u');

@$core.Deprecated('Use outboxAddResponseDescriptor instead')
const OutboxAddResponse$json = {
  '1': 'OutboxAddResponse',
  '2': [
    {
      '1': 'item',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.wren.agent.v1.OutboxItem',
      '10': 'item'
    },
  ],
};

/// Descriptor for `OutboxAddResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List outboxAddResponseDescriptor = $convert.base64Decode(
    'ChFPdXRib3hBZGRSZXNwb25zZRItCgRpdGVtGAEgASgLMhkud3Jlbi5hZ2VudC52MS5PdXRib3'
    'hJdGVtUgRpdGVt');

@$core.Deprecated('Use outboxEditRequestDescriptor instead')
const OutboxEditRequest$json = {
  '1': 'OutboxEditRequest',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'tab', '3': 2, '4': 1, '5': 9, '10': 'tab'},
    {'1': 'id', '3': 3, '4': 1, '5': 9, '10': 'id'},
    {'1': 'text', '3': 4, '4': 1, '5': 9, '10': 'text'},
    {'1': 'attachments_json', '3': 5, '4': 1, '5': 12, '10': 'attachmentsJson'},
  ],
};

/// Descriptor for `OutboxEditRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List outboxEditRequestDescriptor = $convert.base64Decode(
    'ChFPdXRib3hFZGl0UmVxdWVzdBIOCgJ3cxgBIAEoCVICd3MSEAoDdGFiGAIgASgJUgN0YWISDg'
    'oCaWQYAyABKAlSAmlkEhIKBHRleHQYBCABKAlSBHRleHQSKQoQYXR0YWNobWVudHNfanNvbhgF'
    'IAEoDFIPYXR0YWNobWVudHNKc29u');

@$core.Deprecated('Use outboxEditResponseDescriptor instead')
const OutboxEditResponse$json = {
  '1': 'OutboxEditResponse',
  '2': [
    {
      '1': 'item',
      '3': 1,
      '4': 1,
      '5': 11,
      '6': '.wren.agent.v1.OutboxItem',
      '10': 'item'
    },
  ],
};

/// Descriptor for `OutboxEditResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List outboxEditResponseDescriptor = $convert.base64Decode(
    'ChJPdXRib3hFZGl0UmVzcG9uc2USLQoEaXRlbRgBIAEoCzIZLndyZW4uYWdlbnQudjEuT3V0Ym'
    '94SXRlbVIEaXRlbQ==');

@$core.Deprecated('Use outboxRemoveRequestDescriptor instead')
const OutboxRemoveRequest$json = {
  '1': 'OutboxRemoveRequest',
  '2': [
    {'1': 'ws', '3': 1, '4': 1, '5': 9, '10': 'ws'},
    {'1': 'tab', '3': 2, '4': 1, '5': 9, '10': 'tab'},
    {'1': 'id', '3': 3, '4': 1, '5': 9, '10': 'id'},
  ],
};

/// Descriptor for `OutboxRemoveRequest`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List outboxRemoveRequestDescriptor = $convert.base64Decode(
    'ChNPdXRib3hSZW1vdmVSZXF1ZXN0Eg4KAndzGAEgASgJUgJ3cxIQCgN0YWIYAiABKAlSA3RhYh'
    'IOCgJpZBgDIAEoCVICaWQ=');

@$core.Deprecated('Use outboxRemoveResponseDescriptor instead')
const OutboxRemoveResponse$json = {
  '1': 'OutboxRemoveResponse',
  '2': [
    {'1': 'removed', '3': 1, '4': 1, '5': 8, '10': 'removed'},
  ],
};

/// Descriptor for `OutboxRemoveResponse`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List outboxRemoveResponseDescriptor =
    $convert.base64Decode(
        'ChRPdXRib3hSZW1vdmVSZXNwb25zZRIYCgdyZW1vdmVkGAEgASgIUgdyZW1vdmVk');

@$core.Deprecated('Use dbBridgeFrameDescriptor instead')
const DbBridgeFrame$json = {
  '1': 'DbBridgeFrame',
  '2': [
    {'1': 'id', '3': 1, '4': 1, '5': 9, '10': 'id'},
    {'1': 'type', '3': 2, '4': 1, '5': 9, '10': 'type'},
    {'1': 'device', '3': 3, '4': 1, '5': 9, '10': 'device'},
    {'1': 'json_payload', '3': 4, '4': 1, '5': 12, '10': 'jsonPayload'},
    {'1': 'timestamp_ms', '3': 5, '4': 1, '5': 3, '10': 'timestampMs'},
  ],
};

/// Descriptor for `DbBridgeFrame`. Decode as a `google.protobuf.DescriptorProto`.
final $typed_data.Uint8List dbBridgeFrameDescriptor = $convert.base64Decode(
    'Cg1EYkJyaWRnZUZyYW1lEg4KAmlkGAEgASgJUgJpZBISCgR0eXBlGAIgASgJUgR0eXBlEhYKBm'
    'RldmljZRgDIAEoCVIGZGV2aWNlEiEKDGpzb25fcGF5bG9hZBgEIAEoDFILanNvblBheWxvYWQS'
    'IQoMdGltZXN0YW1wX21zGAUgASgDUgt0aW1lc3RhbXBNcw==');
