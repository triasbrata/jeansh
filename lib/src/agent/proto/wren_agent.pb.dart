// This is a generated file - do not edit.
//
// Generated from wren_agent.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:fixnum/fixnum.dart' as $fixnum;
import 'package:protobuf/protobuf.dart' as $pb;

export 'package:protobuf/protobuf.dart' show GeneratedMessageGenericExtensions;

class VersionRequest extends $pb.GeneratedMessage {
  factory VersionRequest() => VersionRequest._();

  VersionRequest._();

  factory VersionRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      VersionRequest()..mergeFromBuffer(data, registry);
  factory VersionRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      VersionRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'VersionRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: VersionRequest.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  VersionRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  VersionRequest copyWith(void Function(VersionRequest) updates) =>
      super.copyWith((message) => updates(message as VersionRequest))
          as VersionRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use VersionRequest() / VersionRequest.new instead')
  static VersionRequest create() => VersionRequest._();
  static $pb.GeneratedMessage $_createMessage() => VersionRequest._();
  @$core.override
  VersionRequest createEmptyInstance() => VersionRequest._();
  @$core.pragma('dart2js:noInline')
  static VersionRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<VersionRequest>(
          VersionRequest.$_createMessage);
  static VersionRequest? _defaultInstance;
}

class VersionResponse extends $pb.GeneratedMessage {
  factory VersionResponse({
    $core.int? protocol,
    $core.String? version,
    $core.String? pre,
    $core.Iterable<$core.String>? features,
    $core.Iterable<BackendAvailability>? backends,
  }) {
    final result = VersionResponse._();
    if (protocol != null) result.protocol = protocol;
    if (version != null) result.version = version;
    if (pre != null) result.pre = pre;
    if (features != null) result.features.addAll(features);
    if (backends != null) result.backends.addAll(backends);
    return result;
  }

  VersionResponse._();

  factory VersionResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      VersionResponse()..mergeFromBuffer(data, registry);
  factory VersionResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      VersionResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'VersionResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: VersionResponse.$_createMessage)
    ..aI(1, _omitFieldNames ? '' : 'protocol')
    ..aOS(2, _omitFieldNames ? '' : 'version')
    ..aOS(3, _omitFieldNames ? '' : 'pre')
    ..pPS(4, _omitFieldNames ? '' : 'features')
    ..pPM<BackendAvailability>(5, _omitFieldNames ? '' : 'backends',
        subBuilder: BackendAvailability.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  VersionResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  VersionResponse copyWith(void Function(VersionResponse) updates) =>
      super.copyWith((message) => updates(message as VersionResponse))
          as VersionResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use VersionResponse() / VersionResponse.new instead')
  static VersionResponse create() => VersionResponse._();
  static $pb.GeneratedMessage $_createMessage() => VersionResponse._();
  @$core.override
  VersionResponse createEmptyInstance() => VersionResponse._();
  @$core.pragma('dart2js:noInline')
  static VersionResponse getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<VersionResponse>(
          VersionResponse.$_createMessage);
  static VersionResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.int get protocol => $_getIZ(0);
  @$pb.TagNumber(1)
  set protocol($core.int value) => $_setSignedInt32(0, value);
  @$pb.TagNumber(1)
  $core.bool hasProtocol() => $_has(0);
  @$pb.TagNumber(1)
  void clearProtocol() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get version => $_getSZ(1);
  @$pb.TagNumber(2)
  set version($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasVersion() => $_has(1);
  @$pb.TagNumber(2)
  void clearVersion() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get pre => $_getSZ(2);
  @$pb.TagNumber(3)
  set pre($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasPre() => $_has(2);
  @$pb.TagNumber(3)
  void clearPre() => $_clearField(3);

  @$pb.TagNumber(4)
  $pb.PbList<$core.String> get features => $_getList(3);

  @$pb.TagNumber(5)
  $pb.PbList<BackendAvailability> get backends => $_getList(4);
}

class ListBackendsRequest extends $pb.GeneratedMessage {
  factory ListBackendsRequest() => ListBackendsRequest._();

  ListBackendsRequest._();

  factory ListBackendsRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ListBackendsRequest()..mergeFromBuffer(data, registry);
  factory ListBackendsRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ListBackendsRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ListBackendsRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: ListBackendsRequest.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ListBackendsRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ListBackendsRequest copyWith(void Function(ListBackendsRequest) updates) =>
      super.copyWith((message) => updates(message as ListBackendsRequest))
          as ListBackendsRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core
      .Deprecated('Use ListBackendsRequest() / ListBackendsRequest.new instead')
  static ListBackendsRequest create() => ListBackendsRequest._();
  static $pb.GeneratedMessage $_createMessage() => ListBackendsRequest._();
  @$core.override
  ListBackendsRequest createEmptyInstance() => ListBackendsRequest._();
  @$core.pragma('dart2js:noInline')
  static ListBackendsRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ListBackendsRequest>(
          ListBackendsRequest.$_createMessage);
  static ListBackendsRequest? _defaultInstance;
}

class ListBackendsResponse extends $pb.GeneratedMessage {
  factory ListBackendsResponse({
    $core.Iterable<BackendAvailability>? backends,
  }) {
    final result = ListBackendsResponse._();
    if (backends != null) result.backends.addAll(backends);
    return result;
  }

  ListBackendsResponse._();

  factory ListBackendsResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ListBackendsResponse()..mergeFromBuffer(data, registry);
  factory ListBackendsResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ListBackendsResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ListBackendsResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: ListBackendsResponse.$_createMessage)
    ..pPM<BackendAvailability>(1, _omitFieldNames ? '' : 'backends',
        subBuilder: BackendAvailability.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ListBackendsResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ListBackendsResponse copyWith(void Function(ListBackendsResponse) updates) =>
      super.copyWith((message) => updates(message as ListBackendsResponse))
          as ListBackendsResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use ListBackendsResponse() / ListBackendsResponse.new instead')
  static ListBackendsResponse create() => ListBackendsResponse._();
  static $pb.GeneratedMessage $_createMessage() => ListBackendsResponse._();
  @$core.override
  ListBackendsResponse createEmptyInstance() => ListBackendsResponse._();
  @$core.pragma('dart2js:noInline')
  static ListBackendsResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ListBackendsResponse>(
          ListBackendsResponse.$_createMessage);
  static ListBackendsResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<BackendAvailability> get backends => $_getList(0);
}

class BackendAvailability extends $pb.GeneratedMessage {
  factory BackendAvailability({
    $core.String? id,
    $core.String? name,
    $core.bool? available,
    $core.String? path,
    BackendCapabilities? capabilities,
  }) {
    final result = BackendAvailability._();
    if (id != null) result.id = id;
    if (name != null) result.name = name;
    if (available != null) result.available = available;
    if (path != null) result.path = path;
    if (capabilities != null) result.capabilities = capabilities;
    return result;
  }

  BackendAvailability._();

  factory BackendAvailability.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BackendAvailability()..mergeFromBuffer(data, registry);
  factory BackendAvailability.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BackendAvailability()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BackendAvailability',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: BackendAvailability.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'id')
    ..aOS(2, _omitFieldNames ? '' : 'name')
    ..aOB(3, _omitFieldNames ? '' : 'available')
    ..aOS(4, _omitFieldNames ? '' : 'path')
    ..aOM<BackendCapabilities>(5, _omitFieldNames ? '' : 'capabilities',
        subBuilder: BackendCapabilities.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BackendAvailability clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BackendAvailability copyWith(void Function(BackendAvailability) updates) =>
      super.copyWith((message) => updates(message as BackendAvailability))
          as BackendAvailability;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core
      .Deprecated('Use BackendAvailability() / BackendAvailability.new instead')
  static BackendAvailability create() => BackendAvailability._();
  static $pb.GeneratedMessage $_createMessage() => BackendAvailability._();
  @$core.override
  BackendAvailability createEmptyInstance() => BackendAvailability._();
  @$core.pragma('dart2js:noInline')
  static BackendAvailability getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BackendAvailability>(
          BackendAvailability.$_createMessage);
  static BackendAvailability? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get id => $_getSZ(0);
  @$pb.TagNumber(1)
  set id($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasId() => $_has(0);
  @$pb.TagNumber(1)
  void clearId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get name => $_getSZ(1);
  @$pb.TagNumber(2)
  set name($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasName() => $_has(1);
  @$pb.TagNumber(2)
  void clearName() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.bool get available => $_getBF(2);
  @$pb.TagNumber(3)
  set available($core.bool value) => $_setBool(2, value);
  @$pb.TagNumber(3)
  $core.bool hasAvailable() => $_has(2);
  @$pb.TagNumber(3)
  void clearAvailable() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get path => $_getSZ(3);
  @$pb.TagNumber(4)
  set path($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasPath() => $_has(3);
  @$pb.TagNumber(4)
  void clearPath() => $_clearField(4);

  @$pb.TagNumber(5)
  BackendCapabilities get capabilities => $_getN(4);
  @$pb.TagNumber(5)
  set capabilities(BackendCapabilities value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasCapabilities() => $_has(4);
  @$pb.TagNumber(5)
  void clearCapabilities() => $_clearField(5);
  @$pb.TagNumber(5)
  BackendCapabilities ensureCapabilities() => $_ensure(4);
}

class BackendCapabilities extends $pb.GeneratedMessage {
  factory BackendCapabilities({
    $core.String? backend,
    $core.Iterable<$core.String>? modes,
    $core.bool? supportsBypass,
    $core.bool? supportsUltracode,
    $core.bool? supportsEffort,
  }) {
    final result = BackendCapabilities._();
    if (backend != null) result.backend = backend;
    if (modes != null) result.modes.addAll(modes);
    if (supportsBypass != null) result.supportsBypass = supportsBypass;
    if (supportsUltracode != null) result.supportsUltracode = supportsUltracode;
    if (supportsEffort != null) result.supportsEffort = supportsEffort;
    return result;
  }

  BackendCapabilities._();

  factory BackendCapabilities.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BackendCapabilities()..mergeFromBuffer(data, registry);
  factory BackendCapabilities.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      BackendCapabilities()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'BackendCapabilities',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: BackendCapabilities.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'backend')
    ..pPS(2, _omitFieldNames ? '' : 'modes')
    ..aOB(3, _omitFieldNames ? '' : 'supportsBypass')
    ..aOB(4, _omitFieldNames ? '' : 'supportsUltracode')
    ..aOB(5, _omitFieldNames ? '' : 'supportsEffort')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BackendCapabilities clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  BackendCapabilities copyWith(void Function(BackendCapabilities) updates) =>
      super.copyWith((message) => updates(message as BackendCapabilities))
          as BackendCapabilities;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core
      .Deprecated('Use BackendCapabilities() / BackendCapabilities.new instead')
  static BackendCapabilities create() => BackendCapabilities._();
  static $pb.GeneratedMessage $_createMessage() => BackendCapabilities._();
  @$core.override
  BackendCapabilities createEmptyInstance() => BackendCapabilities._();
  @$core.pragma('dart2js:noInline')
  static BackendCapabilities getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<BackendCapabilities>(
          BackendCapabilities.$_createMessage);
  static BackendCapabilities? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get backend => $_getSZ(0);
  @$pb.TagNumber(1)
  set backend($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasBackend() => $_has(0);
  @$pb.TagNumber(1)
  void clearBackend() => $_clearField(1);

  @$pb.TagNumber(2)
  $pb.PbList<$core.String> get modes => $_getList(1);

  @$pb.TagNumber(3)
  $core.bool get supportsBypass => $_getBF(2);
  @$pb.TagNumber(3)
  set supportsBypass($core.bool value) => $_setBool(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSupportsBypass() => $_has(2);
  @$pb.TagNumber(3)
  void clearSupportsBypass() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.bool get supportsUltracode => $_getBF(3);
  @$pb.TagNumber(4)
  set supportsUltracode($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasSupportsUltracode() => $_has(3);
  @$pb.TagNumber(4)
  void clearSupportsUltracode() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.bool get supportsEffort => $_getBF(4);
  @$pb.TagNumber(5)
  set supportsEffort($core.bool value) => $_setBool(4, value);
  @$pb.TagNumber(5)
  $core.bool hasSupportsEffort() => $_has(4);
  @$pb.TagNumber(5)
  void clearSupportsEffort() => $_clearField(5);
}

class GetWorkspacesRequest extends $pb.GeneratedMessage {
  factory GetWorkspacesRequest({
    $core.String? workspaceId,
  }) {
    final result = GetWorkspacesRequest._();
    if (workspaceId != null) result.workspaceId = workspaceId;
    return result;
  }

  GetWorkspacesRequest._();

  factory GetWorkspacesRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GetWorkspacesRequest()..mergeFromBuffer(data, registry);
  factory GetWorkspacesRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GetWorkspacesRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GetWorkspacesRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: GetWorkspacesRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'workspaceId')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GetWorkspacesRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GetWorkspacesRequest copyWith(void Function(GetWorkspacesRequest) updates) =>
      super.copyWith((message) => updates(message as GetWorkspacesRequest))
          as GetWorkspacesRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use GetWorkspacesRequest() / GetWorkspacesRequest.new instead')
  static GetWorkspacesRequest create() => GetWorkspacesRequest._();
  static $pb.GeneratedMessage $_createMessage() => GetWorkspacesRequest._();
  @$core.override
  GetWorkspacesRequest createEmptyInstance() => GetWorkspacesRequest._();
  @$core.pragma('dart2js:noInline')
  static GetWorkspacesRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<GetWorkspacesRequest>(
          GetWorkspacesRequest.$_createMessage);
  static GetWorkspacesRequest? _defaultInstance;

  /// Empty returns all workspaces on this host.
  @$pb.TagNumber(1)
  $core.String get workspaceId => $_getSZ(0);
  @$pb.TagNumber(1)
  set workspaceId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWorkspaceId() => $_has(0);
  @$pb.TagNumber(1)
  void clearWorkspaceId() => $_clearField(1);
}

class WorkspaceDocument extends $pb.GeneratedMessage {
  factory WorkspaceDocument({
    $core.String? id,
    $core.String? updated,
    $core.String? ifUpdated,
    $core.List<$core.int>? jsonPayload,
  }) {
    final result = WorkspaceDocument._();
    if (id != null) result.id = id;
    if (updated != null) result.updated = updated;
    if (ifUpdated != null) result.ifUpdated = ifUpdated;
    if (jsonPayload != null) result.jsonPayload = jsonPayload;
    return result;
  }

  WorkspaceDocument._();

  factory WorkspaceDocument.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      WorkspaceDocument()..mergeFromBuffer(data, registry);
  factory WorkspaceDocument.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      WorkspaceDocument()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'WorkspaceDocument',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: WorkspaceDocument.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'id')
    ..aOS(2, _omitFieldNames ? '' : 'updated')
    ..aOS(3, _omitFieldNames ? '' : 'ifUpdated')
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'jsonPayload', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  WorkspaceDocument clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  WorkspaceDocument copyWith(void Function(WorkspaceDocument) updates) =>
      super.copyWith((message) => updates(message as WorkspaceDocument))
          as WorkspaceDocument;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use WorkspaceDocument() / WorkspaceDocument.new instead')
  static WorkspaceDocument create() => WorkspaceDocument._();
  static $pb.GeneratedMessage $_createMessage() => WorkspaceDocument._();
  @$core.override
  WorkspaceDocument createEmptyInstance() => WorkspaceDocument._();
  @$core.pragma('dart2js:noInline')
  static WorkspaceDocument getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<WorkspaceDocument>(
          WorkspaceDocument.$_createMessage);
  static WorkspaceDocument? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get id => $_getSZ(0);
  @$pb.TagNumber(1)
  set id($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasId() => $_has(0);
  @$pb.TagNumber(1)
  void clearId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get updated => $_getSZ(1);
  @$pb.TagNumber(2)
  set updated($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasUpdated() => $_has(1);
  @$pb.TagNumber(2)
  void clearUpdated() => $_clearField(2);

  /// Optional optimistic-concurrency precondition ("new" or last-seen updated timestamp).
  @$pb.TagNumber(3)
  $core.String get ifUpdated => $_getSZ(2);
  @$pb.TagNumber(3)
  set ifUpdated($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasIfUpdated() => $_has(2);
  @$pb.TagNumber(3)
  void clearIfUpdated() => $_clearField(3);

  /// Canonical v2 workspace JSON payload, preserved losslessly.
  @$pb.TagNumber(4)
  $core.List<$core.int> get jsonPayload => $_getN(3);
  @$pb.TagNumber(4)
  set jsonPayload($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(4)
  $core.bool hasJsonPayload() => $_has(3);
  @$pb.TagNumber(4)
  void clearJsonPayload() => $_clearField(4);
}

class WorkspacesPayload extends $pb.GeneratedMessage {
  factory WorkspacesPayload({
    $core.Iterable<WorkspaceDocument>? workspaces,
    $core.List<$core.int>? prefsJson,
  }) {
    final result = WorkspacesPayload._();
    if (workspaces != null) result.workspaces.addAll(workspaces);
    if (prefsJson != null) result.prefsJson = prefsJson;
    return result;
  }

  WorkspacesPayload._();

  factory WorkspacesPayload.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      WorkspacesPayload()..mergeFromBuffer(data, registry);
  factory WorkspacesPayload.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      WorkspacesPayload()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'WorkspacesPayload',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: WorkspacesPayload.$_createMessage)
    ..pPM<WorkspaceDocument>(1, _omitFieldNames ? '' : 'workspaces',
        subBuilder: WorkspaceDocument.$_createMessage)
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'prefsJson', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  WorkspacesPayload clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  WorkspacesPayload copyWith(void Function(WorkspacesPayload) updates) =>
      super.copyWith((message) => updates(message as WorkspacesPayload))
          as WorkspacesPayload;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use WorkspacesPayload() / WorkspacesPayload.new instead')
  static WorkspacesPayload create() => WorkspacesPayload._();
  static $pb.GeneratedMessage $_createMessage() => WorkspacesPayload._();
  @$core.override
  WorkspacesPayload createEmptyInstance() => WorkspacesPayload._();
  @$core.pragma('dart2js:noInline')
  static WorkspacesPayload getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<WorkspacesPayload>(
          WorkspacesPayload.$_createMessage);
  static WorkspacesPayload? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<WorkspaceDocument> get workspaces => $_getList(0);

  /// Host-level workspace preferences JSON object.
  @$pb.TagNumber(2)
  $core.List<$core.int> get prefsJson => $_getN(1);
  @$pb.TagNumber(2)
  set prefsJson($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasPrefsJson() => $_has(1);
  @$pb.TagNumber(2)
  void clearPrefsJson() => $_clearField(2);
}

class PutWorkspacesResponse extends $pb.GeneratedMessage {
  factory PutWorkspacesResponse({
    $core.Iterable<WorkspaceDocument>? workspaces,
    $core.bool? conflict,
    $core.String? conflictUpdated,
    $core.String? error,
  }) {
    final result = PutWorkspacesResponse._();
    if (workspaces != null) result.workspaces.addAll(workspaces);
    if (conflict != null) result.conflict = conflict;
    if (conflictUpdated != null) result.conflictUpdated = conflictUpdated;
    if (error != null) result.error = error;
    return result;
  }

  PutWorkspacesResponse._();

  factory PutWorkspacesResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      PutWorkspacesResponse()..mergeFromBuffer(data, registry);
  factory PutWorkspacesResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      PutWorkspacesResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'PutWorkspacesResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: PutWorkspacesResponse.$_createMessage)
    ..pPM<WorkspaceDocument>(1, _omitFieldNames ? '' : 'workspaces',
        subBuilder: WorkspaceDocument.$_createMessage)
    ..aOB(2, _omitFieldNames ? '' : 'conflict')
    ..aOS(3, _omitFieldNames ? '' : 'conflictUpdated')
    ..aOS(4, _omitFieldNames ? '' : 'error')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  PutWorkspacesResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  PutWorkspacesResponse copyWith(
          void Function(PutWorkspacesResponse) updates) =>
      super.copyWith((message) => updates(message as PutWorkspacesResponse))
          as PutWorkspacesResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use PutWorkspacesResponse() / PutWorkspacesResponse.new instead')
  static PutWorkspacesResponse create() => PutWorkspacesResponse._();
  static $pb.GeneratedMessage $_createMessage() => PutWorkspacesResponse._();
  @$core.override
  PutWorkspacesResponse createEmptyInstance() => PutWorkspacesResponse._();
  @$core.pragma('dart2js:noInline')
  static PutWorkspacesResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<PutWorkspacesResponse>(
          PutWorkspacesResponse.$_createMessage);
  static PutWorkspacesResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<WorkspaceDocument> get workspaces => $_getList(0);

  @$pb.TagNumber(2)
  $core.bool get conflict => $_getBF(1);
  @$pb.TagNumber(2)
  set conflict($core.bool value) => $_setBool(1, value);
  @$pb.TagNumber(2)
  $core.bool hasConflict() => $_has(1);
  @$pb.TagNumber(2)
  void clearConflict() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get conflictUpdated => $_getSZ(2);
  @$pb.TagNumber(3)
  set conflictUpdated($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasConflictUpdated() => $_has(2);
  @$pb.TagNumber(3)
  void clearConflictUpdated() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get error => $_getSZ(3);
  @$pb.TagNumber(4)
  set error($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasError() => $_has(3);
  @$pb.TagNumber(4)
  void clearError() => $_clearField(4);
}

class ListTabsRequest extends $pb.GeneratedMessage {
  factory ListTabsRequest({
    $core.String? ws,
  }) {
    final result = ListTabsRequest._();
    if (ws != null) result.ws = ws;
    return result;
  }

  ListTabsRequest._();

  factory ListTabsRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ListTabsRequest()..mergeFromBuffer(data, registry);
  factory ListTabsRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ListTabsRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ListTabsRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: ListTabsRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ListTabsRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ListTabsRequest copyWith(void Function(ListTabsRequest) updates) =>
      super.copyWith((message) => updates(message as ListTabsRequest))
          as ListTabsRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ListTabsRequest() / ListTabsRequest.new instead')
  static ListTabsRequest create() => ListTabsRequest._();
  static $pb.GeneratedMessage $_createMessage() => ListTabsRequest._();
  @$core.override
  ListTabsRequest createEmptyInstance() => ListTabsRequest._();
  @$core.pragma('dart2js:noInline')
  static ListTabsRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ListTabsRequest>(
          ListTabsRequest.$_createMessage);
  static ListTabsRequest? _defaultInstance;

  /// Empty lists tabs across all workspaces.
  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);
}

class ListTabsResponse extends $pb.GeneratedMessage {
  factory ListTabsResponse({
    $core.Iterable<TabInfo>? tabs,
  }) {
    final result = ListTabsResponse._();
    if (tabs != null) result.tabs.addAll(tabs);
    return result;
  }

  ListTabsResponse._();

  factory ListTabsResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ListTabsResponse()..mergeFromBuffer(data, registry);
  factory ListTabsResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ListTabsResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ListTabsResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: ListTabsResponse.$_createMessage)
    ..pPM<TabInfo>(1, _omitFieldNames ? '' : 'tabs',
        subBuilder: TabInfo.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ListTabsResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ListTabsResponse copyWith(void Function(ListTabsResponse) updates) =>
      super.copyWith((message) => updates(message as ListTabsResponse))
          as ListTabsResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ListTabsResponse() / ListTabsResponse.new instead')
  static ListTabsResponse create() => ListTabsResponse._();
  static $pb.GeneratedMessage $_createMessage() => ListTabsResponse._();
  @$core.override
  ListTabsResponse createEmptyInstance() => ListTabsResponse._();
  @$core.pragma('dart2js:noInline')
  static ListTabsResponse getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<ListTabsResponse>(
          ListTabsResponse.$_createMessage);
  static ListTabsResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<TabInfo> get tabs => $_getList(0);
}

class TabInfo extends $pb.GeneratedMessage {
  factory TabInfo({
    $core.String? ws,
    $core.String? tab,
    $core.String? backend,
    $core.String? session,
    $core.int? pid,
    $core.int? claudePid,
    $core.bool? alive,
    $core.String? state,
    $fixnum.Int64? idleSecs,
    $core.String? idleSet,
    $core.int? bg,
    $core.int? cron,
    $fixnum.Int64? nextRunMs,
    $fixnum.Int64? sleepAtMs,
    $core.String? restartPending,
    $core.bool? turn,
    $core.int? asking,
    $core.int? jobs,
    $core.String? claudeInstalled,
    $core.String? limit,
    $fixnum.Int64? limitAtMs,
    $core.bool? needsReload,
    $core.String? cwd,
    $core.String? name,
    $core.String? started,
    $core.bool? exited,
    $core.int? exitCode,
  }) {
    final result = TabInfo._();
    if (ws != null) result.ws = ws;
    if (tab != null) result.tab = tab;
    if (backend != null) result.backend = backend;
    if (session != null) result.session = session;
    if (pid != null) result.pid = pid;
    if (claudePid != null) result.claudePid = claudePid;
    if (alive != null) result.alive = alive;
    if (state != null) result.state = state;
    if (idleSecs != null) result.idleSecs = idleSecs;
    if (idleSet != null) result.idleSet = idleSet;
    if (bg != null) result.bg = bg;
    if (cron != null) result.cron = cron;
    if (nextRunMs != null) result.nextRunMs = nextRunMs;
    if (sleepAtMs != null) result.sleepAtMs = sleepAtMs;
    if (restartPending != null) result.restartPending = restartPending;
    if (turn != null) result.turn = turn;
    if (asking != null) result.asking = asking;
    if (jobs != null) result.jobs = jobs;
    if (claudeInstalled != null) result.claudeInstalled = claudeInstalled;
    if (limit != null) result.limit = limit;
    if (limitAtMs != null) result.limitAtMs = limitAtMs;
    if (needsReload != null) result.needsReload = needsReload;
    if (cwd != null) result.cwd = cwd;
    if (name != null) result.name = name;
    if (started != null) result.started = started;
    if (exited != null) result.exited = exited;
    if (exitCode != null) result.exitCode = exitCode;
    return result;
  }

  TabInfo._();

  factory TabInfo.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      TabInfo()..mergeFromBuffer(data, registry);
  factory TabInfo.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      TabInfo()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'TabInfo',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: TabInfo.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'tab')
    ..aOS(3, _omitFieldNames ? '' : 'backend')
    ..aOS(4, _omitFieldNames ? '' : 'session')
    ..aI(5, _omitFieldNames ? '' : 'pid')
    ..aI(6, _omitFieldNames ? '' : 'claudePid')
    ..aOB(7, _omitFieldNames ? '' : 'alive')
    ..aOS(8, _omitFieldNames ? '' : 'state')
    ..aInt64(9, _omitFieldNames ? '' : 'idleSecs')
    ..aOS(10, _omitFieldNames ? '' : 'idleSet')
    ..aI(11, _omitFieldNames ? '' : 'bg')
    ..aI(12, _omitFieldNames ? '' : 'cron')
    ..aInt64(13, _omitFieldNames ? '' : 'nextRunMs')
    ..aInt64(14, _omitFieldNames ? '' : 'sleepAtMs')
    ..aOS(15, _omitFieldNames ? '' : 'restartPending')
    ..aOB(16, _omitFieldNames ? '' : 'turn')
    ..aI(17, _omitFieldNames ? '' : 'asking')
    ..aI(18, _omitFieldNames ? '' : 'jobs')
    ..aOS(19, _omitFieldNames ? '' : 'claudeInstalled')
    ..aOS(20, _omitFieldNames ? '' : 'limit')
    ..aInt64(21, _omitFieldNames ? '' : 'limitAtMs')
    ..aOB(22, _omitFieldNames ? '' : 'needsReload')
    ..aOS(23, _omitFieldNames ? '' : 'cwd')
    ..aOS(24, _omitFieldNames ? '' : 'name')
    ..aOS(25, _omitFieldNames ? '' : 'started')
    ..aOB(26, _omitFieldNames ? '' : 'exited')
    ..aI(27, _omitFieldNames ? '' : 'exitCode')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  TabInfo clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  TabInfo copyWith(void Function(TabInfo) updates) =>
      super.copyWith((message) => updates(message as TabInfo)) as TabInfo;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use TabInfo() / TabInfo.new instead')
  static TabInfo create() => TabInfo._();
  static $pb.GeneratedMessage $_createMessage() => TabInfo._();
  @$core.override
  TabInfo createEmptyInstance() => TabInfo._();
  @$core.pragma('dart2js:noInline')
  static TabInfo getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<TabInfo>(TabInfo.$_createMessage);
  static TabInfo? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get tab => $_getSZ(1);
  @$pb.TagNumber(2)
  set tab($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTab() => $_has(1);
  @$pb.TagNumber(2)
  void clearTab() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get backend => $_getSZ(2);
  @$pb.TagNumber(3)
  set backend($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasBackend() => $_has(2);
  @$pb.TagNumber(3)
  void clearBackend() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get session => $_getSZ(3);
  @$pb.TagNumber(4)
  set session($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasSession() => $_has(3);
  @$pb.TagNumber(4)
  void clearSession() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.int get pid => $_getIZ(4);
  @$pb.TagNumber(5)
  set pid($core.int value) => $_setSignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasPid() => $_has(4);
  @$pb.TagNumber(5)
  void clearPid() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.int get claudePid => $_getIZ(5);
  @$pb.TagNumber(6)
  set claudePid($core.int value) => $_setSignedInt32(5, value);
  @$pb.TagNumber(6)
  $core.bool hasClaudePid() => $_has(5);
  @$pb.TagNumber(6)
  void clearClaudePid() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.bool get alive => $_getBF(6);
  @$pb.TagNumber(7)
  set alive($core.bool value) => $_setBool(6, value);
  @$pb.TagNumber(7)
  $core.bool hasAlive() => $_has(6);
  @$pb.TagNumber(7)
  void clearAlive() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.String get state => $_getSZ(7);
  @$pb.TagNumber(8)
  set state($core.String value) => $_setString(7, value);
  @$pb.TagNumber(8)
  $core.bool hasState() => $_has(7);
  @$pb.TagNumber(8)
  void clearState() => $_clearField(8);

  @$pb.TagNumber(9)
  $fixnum.Int64 get idleSecs => $_getI64(8);
  @$pb.TagNumber(9)
  set idleSecs($fixnum.Int64 value) => $_setInt64(8, value);
  @$pb.TagNumber(9)
  $core.bool hasIdleSecs() => $_has(8);
  @$pb.TagNumber(9)
  void clearIdleSecs() => $_clearField(9);

  @$pb.TagNumber(10)
  $core.String get idleSet => $_getSZ(9);
  @$pb.TagNumber(10)
  set idleSet($core.String value) => $_setString(9, value);
  @$pb.TagNumber(10)
  $core.bool hasIdleSet() => $_has(9);
  @$pb.TagNumber(10)
  void clearIdleSet() => $_clearField(10);

  @$pb.TagNumber(11)
  $core.int get bg => $_getIZ(10);
  @$pb.TagNumber(11)
  set bg($core.int value) => $_setSignedInt32(10, value);
  @$pb.TagNumber(11)
  $core.bool hasBg() => $_has(10);
  @$pb.TagNumber(11)
  void clearBg() => $_clearField(11);

  @$pb.TagNumber(12)
  $core.int get cron => $_getIZ(11);
  @$pb.TagNumber(12)
  set cron($core.int value) => $_setSignedInt32(11, value);
  @$pb.TagNumber(12)
  $core.bool hasCron() => $_has(11);
  @$pb.TagNumber(12)
  void clearCron() => $_clearField(12);

  @$pb.TagNumber(13)
  $fixnum.Int64 get nextRunMs => $_getI64(12);
  @$pb.TagNumber(13)
  set nextRunMs($fixnum.Int64 value) => $_setInt64(12, value);
  @$pb.TagNumber(13)
  $core.bool hasNextRunMs() => $_has(12);
  @$pb.TagNumber(13)
  void clearNextRunMs() => $_clearField(13);

  @$pb.TagNumber(14)
  $fixnum.Int64 get sleepAtMs => $_getI64(13);
  @$pb.TagNumber(14)
  set sleepAtMs($fixnum.Int64 value) => $_setInt64(13, value);
  @$pb.TagNumber(14)
  $core.bool hasSleepAtMs() => $_has(13);
  @$pb.TagNumber(14)
  void clearSleepAtMs() => $_clearField(14);

  @$pb.TagNumber(15)
  $core.String get restartPending => $_getSZ(14);
  @$pb.TagNumber(15)
  set restartPending($core.String value) => $_setString(14, value);
  @$pb.TagNumber(15)
  $core.bool hasRestartPending() => $_has(14);
  @$pb.TagNumber(15)
  void clearRestartPending() => $_clearField(15);

  @$pb.TagNumber(16)
  $core.bool get turn => $_getBF(15);
  @$pb.TagNumber(16)
  set turn($core.bool value) => $_setBool(15, value);
  @$pb.TagNumber(16)
  $core.bool hasTurn() => $_has(15);
  @$pb.TagNumber(16)
  void clearTurn() => $_clearField(16);

  @$pb.TagNumber(17)
  $core.int get asking => $_getIZ(16);
  @$pb.TagNumber(17)
  set asking($core.int value) => $_setSignedInt32(16, value);
  @$pb.TagNumber(17)
  $core.bool hasAsking() => $_has(16);
  @$pb.TagNumber(17)
  void clearAsking() => $_clearField(17);

  @$pb.TagNumber(18)
  $core.int get jobs => $_getIZ(17);
  @$pb.TagNumber(18)
  set jobs($core.int value) => $_setSignedInt32(17, value);
  @$pb.TagNumber(18)
  $core.bool hasJobs() => $_has(17);
  @$pb.TagNumber(18)
  void clearJobs() => $_clearField(18);

  @$pb.TagNumber(19)
  $core.String get claudeInstalled => $_getSZ(18);
  @$pb.TagNumber(19)
  set claudeInstalled($core.String value) => $_setString(18, value);
  @$pb.TagNumber(19)
  $core.bool hasClaudeInstalled() => $_has(18);
  @$pb.TagNumber(19)
  void clearClaudeInstalled() => $_clearField(19);

  @$pb.TagNumber(20)
  $core.String get limit => $_getSZ(19);
  @$pb.TagNumber(20)
  set limit($core.String value) => $_setString(19, value);
  @$pb.TagNumber(20)
  $core.bool hasLimit() => $_has(19);
  @$pb.TagNumber(20)
  void clearLimit() => $_clearField(20);

  @$pb.TagNumber(21)
  $fixnum.Int64 get limitAtMs => $_getI64(20);
  @$pb.TagNumber(21)
  set limitAtMs($fixnum.Int64 value) => $_setInt64(20, value);
  @$pb.TagNumber(21)
  $core.bool hasLimitAtMs() => $_has(20);
  @$pb.TagNumber(21)
  void clearLimitAtMs() => $_clearField(21);

  @$pb.TagNumber(22)
  $core.bool get needsReload => $_getBF(21);
  @$pb.TagNumber(22)
  set needsReload($core.bool value) => $_setBool(21, value);
  @$pb.TagNumber(22)
  $core.bool hasNeedsReload() => $_has(21);
  @$pb.TagNumber(22)
  void clearNeedsReload() => $_clearField(22);

  @$pb.TagNumber(23)
  $core.String get cwd => $_getSZ(22);
  @$pb.TagNumber(23)
  set cwd($core.String value) => $_setString(22, value);
  @$pb.TagNumber(23)
  $core.bool hasCwd() => $_has(22);
  @$pb.TagNumber(23)
  void clearCwd() => $_clearField(23);

  @$pb.TagNumber(24)
  $core.String get name => $_getSZ(23);
  @$pb.TagNumber(24)
  set name($core.String value) => $_setString(23, value);
  @$pb.TagNumber(24)
  $core.bool hasName() => $_has(23);
  @$pb.TagNumber(24)
  void clearName() => $_clearField(24);

  @$pb.TagNumber(25)
  $core.String get started => $_getSZ(24);
  @$pb.TagNumber(25)
  set started($core.String value) => $_setString(24, value);
  @$pb.TagNumber(25)
  $core.bool hasStarted() => $_has(24);
  @$pb.TagNumber(25)
  void clearStarted() => $_clearField(25);

  @$pb.TagNumber(26)
  $core.bool get exited => $_getBF(25);
  @$pb.TagNumber(26)
  set exited($core.bool value) => $_setBool(25, value);
  @$pb.TagNumber(26)
  $core.bool hasExited() => $_has(25);
  @$pb.TagNumber(26)
  void clearExited() => $_clearField(26);

  @$pb.TagNumber(27)
  $core.int get exitCode => $_getIZ(26);
  @$pb.TagNumber(27)
  set exitCode($core.int value) => $_setSignedInt32(26, value);
  @$pb.TagNumber(27)
  $core.bool hasExitCode() => $_has(26);
  @$pb.TagNumber(27)
  void clearExitCode() => $_clearField(27);
}

class StartTabRequest extends $pb.GeneratedMessage {
  factory StartTabRequest({
    $core.String? ws,
    $core.String? tab,
    $core.String? cwd,
    $core.String? name,
    $core.String? model,
    $core.String? permissionMode,
    $core.String? backend,
    $core.String? resume,
    $core.String? idle,
    $core.String? via,
    $core.Iterable<$core.String>? extraArgs,
  }) {
    final result = StartTabRequest._();
    if (ws != null) result.ws = ws;
    if (tab != null) result.tab = tab;
    if (cwd != null) result.cwd = cwd;
    if (name != null) result.name = name;
    if (model != null) result.model = model;
    if (permissionMode != null) result.permissionMode = permissionMode;
    if (backend != null) result.backend = backend;
    if (resume != null) result.resume = resume;
    if (idle != null) result.idle = idle;
    if (via != null) result.via = via;
    if (extraArgs != null) result.extraArgs.addAll(extraArgs);
    return result;
  }

  StartTabRequest._();

  factory StartTabRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      StartTabRequest()..mergeFromBuffer(data, registry);
  factory StartTabRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      StartTabRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'StartTabRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: StartTabRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'tab')
    ..aOS(3, _omitFieldNames ? '' : 'cwd')
    ..aOS(4, _omitFieldNames ? '' : 'name')
    ..aOS(5, _omitFieldNames ? '' : 'model')
    ..aOS(6, _omitFieldNames ? '' : 'permissionMode')
    ..aOS(7, _omitFieldNames ? '' : 'backend')
    ..aOS(8, _omitFieldNames ? '' : 'resume')
    ..aOS(9, _omitFieldNames ? '' : 'idle')
    ..aOS(10, _omitFieldNames ? '' : 'via')
    ..pPS(11, _omitFieldNames ? '' : 'extraArgs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  StartTabRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  StartTabRequest copyWith(void Function(StartTabRequest) updates) =>
      super.copyWith((message) => updates(message as StartTabRequest))
          as StartTabRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use StartTabRequest() / StartTabRequest.new instead')
  static StartTabRequest create() => StartTabRequest._();
  static $pb.GeneratedMessage $_createMessage() => StartTabRequest._();
  @$core.override
  StartTabRequest createEmptyInstance() => StartTabRequest._();
  @$core.pragma('dart2js:noInline')
  static StartTabRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<StartTabRequest>(
          StartTabRequest.$_createMessage);
  static StartTabRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get tab => $_getSZ(1);
  @$pb.TagNumber(2)
  set tab($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTab() => $_has(1);
  @$pb.TagNumber(2)
  void clearTab() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get cwd => $_getSZ(2);
  @$pb.TagNumber(3)
  set cwd($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasCwd() => $_has(2);
  @$pb.TagNumber(3)
  void clearCwd() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get name => $_getSZ(3);
  @$pb.TagNumber(4)
  set name($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasName() => $_has(3);
  @$pb.TagNumber(4)
  void clearName() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get model => $_getSZ(4);
  @$pb.TagNumber(5)
  set model($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasModel() => $_has(4);
  @$pb.TagNumber(5)
  void clearModel() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get permissionMode => $_getSZ(5);
  @$pb.TagNumber(6)
  set permissionMode($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasPermissionMode() => $_has(5);
  @$pb.TagNumber(6)
  void clearPermissionMode() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.String get backend => $_getSZ(6);
  @$pb.TagNumber(7)
  set backend($core.String value) => $_setString(6, value);
  @$pb.TagNumber(7)
  $core.bool hasBackend() => $_has(6);
  @$pb.TagNumber(7)
  void clearBackend() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.String get resume => $_getSZ(7);
  @$pb.TagNumber(8)
  set resume($core.String value) => $_setString(7, value);
  @$pb.TagNumber(8)
  $core.bool hasResume() => $_has(7);
  @$pb.TagNumber(8)
  void clearResume() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.String get idle => $_getSZ(8);
  @$pb.TagNumber(9)
  set idle($core.String value) => $_setString(8, value);
  @$pb.TagNumber(9)
  $core.bool hasIdle() => $_has(8);
  @$pb.TagNumber(9)
  void clearIdle() => $_clearField(9);

  @$pb.TagNumber(10)
  $core.String get via => $_getSZ(9);
  @$pb.TagNumber(10)
  set via($core.String value) => $_setString(9, value);
  @$pb.TagNumber(10)
  $core.bool hasVia() => $_has(9);
  @$pb.TagNumber(10)
  void clearVia() => $_clearField(10);

  @$pb.TagNumber(11)
  $pb.PbList<$core.String> get extraArgs => $_getList(10);
}

class StartTabResponse extends $pb.GeneratedMessage {
  factory StartTabResponse({
    $core.String? agent,
    $core.String? session,
    $core.String? backend,
    $core.int? pid,
    $core.bool? wasRunning,
    $core.String? state,
  }) {
    final result = StartTabResponse._();
    if (agent != null) result.agent = agent;
    if (session != null) result.session = session;
    if (backend != null) result.backend = backend;
    if (pid != null) result.pid = pid;
    if (wasRunning != null) result.wasRunning = wasRunning;
    if (state != null) result.state = state;
    return result;
  }

  StartTabResponse._();

  factory StartTabResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      StartTabResponse()..mergeFromBuffer(data, registry);
  factory StartTabResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      StartTabResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'StartTabResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: StartTabResponse.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'agent')
    ..aOS(2, _omitFieldNames ? '' : 'session')
    ..aOS(3, _omitFieldNames ? '' : 'backend')
    ..aI(4, _omitFieldNames ? '' : 'pid')
    ..aOB(5, _omitFieldNames ? '' : 'wasRunning')
    ..aOS(6, _omitFieldNames ? '' : 'state')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  StartTabResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  StartTabResponse copyWith(void Function(StartTabResponse) updates) =>
      super.copyWith((message) => updates(message as StartTabResponse))
          as StartTabResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use StartTabResponse() / StartTabResponse.new instead')
  static StartTabResponse create() => StartTabResponse._();
  static $pb.GeneratedMessage $_createMessage() => StartTabResponse._();
  @$core.override
  StartTabResponse createEmptyInstance() => StartTabResponse._();
  @$core.pragma('dart2js:noInline')
  static StartTabResponse getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<StartTabResponse>(
          StartTabResponse.$_createMessage);
  static StartTabResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get agent => $_getSZ(0);
  @$pb.TagNumber(1)
  set agent($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasAgent() => $_has(0);
  @$pb.TagNumber(1)
  void clearAgent() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get session => $_getSZ(1);
  @$pb.TagNumber(2)
  set session($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSession() => $_has(1);
  @$pb.TagNumber(2)
  void clearSession() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get backend => $_getSZ(2);
  @$pb.TagNumber(3)
  set backend($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasBackend() => $_has(2);
  @$pb.TagNumber(3)
  void clearBackend() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.int get pid => $_getIZ(3);
  @$pb.TagNumber(4)
  set pid($core.int value) => $_setSignedInt32(3, value);
  @$pb.TagNumber(4)
  $core.bool hasPid() => $_has(3);
  @$pb.TagNumber(4)
  void clearPid() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.bool get wasRunning => $_getBF(4);
  @$pb.TagNumber(5)
  set wasRunning($core.bool value) => $_setBool(4, value);
  @$pb.TagNumber(5)
  $core.bool hasWasRunning() => $_has(4);
  @$pb.TagNumber(5)
  void clearWasRunning() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get state => $_getSZ(5);
  @$pb.TagNumber(6)
  set state($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasState() => $_has(5);
  @$pb.TagNumber(6)
  void clearState() => $_clearField(6);
}

class StopTabRequest extends $pb.GeneratedMessage {
  factory StopTabRequest({
    $core.String? ws,
    $core.String? tab,
    $core.bool? reload,
    $core.bool? ifIdle,
  }) {
    final result = StopTabRequest._();
    if (ws != null) result.ws = ws;
    if (tab != null) result.tab = tab;
    if (reload != null) result.reload = reload;
    if (ifIdle != null) result.ifIdle = ifIdle;
    return result;
  }

  StopTabRequest._();

  factory StopTabRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      StopTabRequest()..mergeFromBuffer(data, registry);
  factory StopTabRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      StopTabRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'StopTabRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: StopTabRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'tab')
    ..aOB(3, _omitFieldNames ? '' : 'reload')
    ..aOB(4, _omitFieldNames ? '' : 'ifIdle')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  StopTabRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  StopTabRequest copyWith(void Function(StopTabRequest) updates) =>
      super.copyWith((message) => updates(message as StopTabRequest))
          as StopTabRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use StopTabRequest() / StopTabRequest.new instead')
  static StopTabRequest create() => StopTabRequest._();
  static $pb.GeneratedMessage $_createMessage() => StopTabRequest._();
  @$core.override
  StopTabRequest createEmptyInstance() => StopTabRequest._();
  @$core.pragma('dart2js:noInline')
  static StopTabRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<StopTabRequest>(
          StopTabRequest.$_createMessage);
  static StopTabRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get tab => $_getSZ(1);
  @$pb.TagNumber(2)
  set tab($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTab() => $_has(1);
  @$pb.TagNumber(2)
  void clearTab() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.bool get reload => $_getBF(2);
  @$pb.TagNumber(3)
  set reload($core.bool value) => $_setBool(2, value);
  @$pb.TagNumber(3)
  $core.bool hasReload() => $_has(2);
  @$pb.TagNumber(3)
  void clearReload() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.bool get ifIdle => $_getBF(3);
  @$pb.TagNumber(4)
  set ifIdle($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasIfIdle() => $_has(3);
  @$pb.TagNumber(4)
  void clearIfIdle() => $_clearField(4);
}

class StopTabResponse extends $pb.GeneratedMessage {
  factory StopTabResponse({
    $core.bool? stopped,
    $core.bool? wasAlive,
    $core.bool? busy,
    $core.String? error,
  }) {
    final result = StopTabResponse._();
    if (stopped != null) result.stopped = stopped;
    if (wasAlive != null) result.wasAlive = wasAlive;
    if (busy != null) result.busy = busy;
    if (error != null) result.error = error;
    return result;
  }

  StopTabResponse._();

  factory StopTabResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      StopTabResponse()..mergeFromBuffer(data, registry);
  factory StopTabResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      StopTabResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'StopTabResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: StopTabResponse.$_createMessage)
    ..aOB(1, _omitFieldNames ? '' : 'stopped')
    ..aOB(2, _omitFieldNames ? '' : 'wasAlive')
    ..aOB(3, _omitFieldNames ? '' : 'busy')
    ..aOS(4, _omitFieldNames ? '' : 'error')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  StopTabResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  StopTabResponse copyWith(void Function(StopTabResponse) updates) =>
      super.copyWith((message) => updates(message as StopTabResponse))
          as StopTabResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use StopTabResponse() / StopTabResponse.new instead')
  static StopTabResponse create() => StopTabResponse._();
  static $pb.GeneratedMessage $_createMessage() => StopTabResponse._();
  @$core.override
  StopTabResponse createEmptyInstance() => StopTabResponse._();
  @$core.pragma('dart2js:noInline')
  static StopTabResponse getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<StopTabResponse>(
          StopTabResponse.$_createMessage);
  static StopTabResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.bool get stopped => $_getBF(0);
  @$pb.TagNumber(1)
  set stopped($core.bool value) => $_setBool(0, value);
  @$pb.TagNumber(1)
  $core.bool hasStopped() => $_has(0);
  @$pb.TagNumber(1)
  void clearStopped() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.bool get wasAlive => $_getBF(1);
  @$pb.TagNumber(2)
  set wasAlive($core.bool value) => $_setBool(1, value);
  @$pb.TagNumber(2)
  $core.bool hasWasAlive() => $_has(1);
  @$pb.TagNumber(2)
  void clearWasAlive() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.bool get busy => $_getBF(2);
  @$pb.TagNumber(3)
  set busy($core.bool value) => $_setBool(2, value);
  @$pb.TagNumber(3)
  $core.bool hasBusy() => $_has(2);
  @$pb.TagNumber(3)
  void clearBusy() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get error => $_getSZ(3);
  @$pb.TagNumber(4)
  set error($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasError() => $_has(3);
  @$pb.TagNumber(4)
  void clearError() => $_clearField(4);
}

class SwitchBackendRequest extends $pb.GeneratedMessage {
  factory SwitchBackendRequest({
    $core.String? ws,
    $core.String? tab,
    $core.String? targetBackend,
    $core.bool? force,
    $core.String? requestId,
    $core.String? deviceLabel,
  }) {
    final result = SwitchBackendRequest._();
    if (ws != null) result.ws = ws;
    if (tab != null) result.tab = tab;
    if (targetBackend != null) result.targetBackend = targetBackend;
    if (force != null) result.force = force;
    if (requestId != null) result.requestId = requestId;
    if (deviceLabel != null) result.deviceLabel = deviceLabel;
    return result;
  }

  SwitchBackendRequest._();

  factory SwitchBackendRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SwitchBackendRequest()..mergeFromBuffer(data, registry);
  factory SwitchBackendRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SwitchBackendRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SwitchBackendRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: SwitchBackendRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'tab')
    ..aOS(3, _omitFieldNames ? '' : 'targetBackend')
    ..aOB(4, _omitFieldNames ? '' : 'force')
    ..aOS(5, _omitFieldNames ? '' : 'requestId')
    ..aOS(6, _omitFieldNames ? '' : 'deviceLabel')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SwitchBackendRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SwitchBackendRequest copyWith(void Function(SwitchBackendRequest) updates) =>
      super.copyWith((message) => updates(message as SwitchBackendRequest))
          as SwitchBackendRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use SwitchBackendRequest() / SwitchBackendRequest.new instead')
  static SwitchBackendRequest create() => SwitchBackendRequest._();
  static $pb.GeneratedMessage $_createMessage() => SwitchBackendRequest._();
  @$core.override
  SwitchBackendRequest createEmptyInstance() => SwitchBackendRequest._();
  @$core.pragma('dart2js:noInline')
  static SwitchBackendRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SwitchBackendRequest>(
          SwitchBackendRequest.$_createMessage);
  static SwitchBackendRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get tab => $_getSZ(1);
  @$pb.TagNumber(2)
  set tab($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTab() => $_has(1);
  @$pb.TagNumber(2)
  void clearTab() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get targetBackend => $_getSZ(2);
  @$pb.TagNumber(3)
  set targetBackend($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasTargetBackend() => $_has(2);
  @$pb.TagNumber(3)
  void clearTargetBackend() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.bool get force => $_getBF(3);
  @$pb.TagNumber(4)
  set force($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasForce() => $_has(3);
  @$pb.TagNumber(4)
  void clearForce() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get requestId => $_getSZ(4);
  @$pb.TagNumber(5)
  set requestId($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasRequestId() => $_has(4);
  @$pb.TagNumber(5)
  void clearRequestId() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get deviceLabel => $_getSZ(5);
  @$pb.TagNumber(6)
  set deviceLabel($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasDeviceLabel() => $_has(5);
  @$pb.TagNumber(6)
  void clearDeviceLabel() => $_clearField(6);
}

class SwitchBackendResponse extends $pb.GeneratedMessage {
  factory SwitchBackendResponse({
    $core.bool? switched,
    $core.String? fromBackend,
    $core.String? toBackend,
    $core.String? notice,
    BackendCapabilities? capabilities,
    $core.String? model,
    $core.String? permissionMode,
    $core.String? effort,
    $core.String? error,
  }) {
    final result = SwitchBackendResponse._();
    if (switched != null) result.switched = switched;
    if (fromBackend != null) result.fromBackend = fromBackend;
    if (toBackend != null) result.toBackend = toBackend;
    if (notice != null) result.notice = notice;
    if (capabilities != null) result.capabilities = capabilities;
    if (model != null) result.model = model;
    if (permissionMode != null) result.permissionMode = permissionMode;
    if (effort != null) result.effort = effort;
    if (error != null) result.error = error;
    return result;
  }

  SwitchBackendResponse._();

  factory SwitchBackendResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SwitchBackendResponse()..mergeFromBuffer(data, registry);
  factory SwitchBackendResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SwitchBackendResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SwitchBackendResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: SwitchBackendResponse.$_createMessage)
    ..aOB(1, _omitFieldNames ? '' : 'switched')
    ..aOS(2, _omitFieldNames ? '' : 'fromBackend')
    ..aOS(3, _omitFieldNames ? '' : 'toBackend')
    ..aOS(4, _omitFieldNames ? '' : 'notice')
    ..aOM<BackendCapabilities>(5, _omitFieldNames ? '' : 'capabilities',
        subBuilder: BackendCapabilities.$_createMessage)
    ..aOS(6, _omitFieldNames ? '' : 'model')
    ..aOS(7, _omitFieldNames ? '' : 'permissionMode')
    ..aOS(8, _omitFieldNames ? '' : 'effort')
    ..aOS(9, _omitFieldNames ? '' : 'error')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SwitchBackendResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SwitchBackendResponse copyWith(
          void Function(SwitchBackendResponse) updates) =>
      super.copyWith((message) => updates(message as SwitchBackendResponse))
          as SwitchBackendResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use SwitchBackendResponse() / SwitchBackendResponse.new instead')
  static SwitchBackendResponse create() => SwitchBackendResponse._();
  static $pb.GeneratedMessage $_createMessage() => SwitchBackendResponse._();
  @$core.override
  SwitchBackendResponse createEmptyInstance() => SwitchBackendResponse._();
  @$core.pragma('dart2js:noInline')
  static SwitchBackendResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SwitchBackendResponse>(
          SwitchBackendResponse.$_createMessage);
  static SwitchBackendResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.bool get switched => $_getBF(0);
  @$pb.TagNumber(1)
  set switched($core.bool value) => $_setBool(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSwitched() => $_has(0);
  @$pb.TagNumber(1)
  void clearSwitched() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get fromBackend => $_getSZ(1);
  @$pb.TagNumber(2)
  set fromBackend($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasFromBackend() => $_has(1);
  @$pb.TagNumber(2)
  void clearFromBackend() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get toBackend => $_getSZ(2);
  @$pb.TagNumber(3)
  set toBackend($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasToBackend() => $_has(2);
  @$pb.TagNumber(3)
  void clearToBackend() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get notice => $_getSZ(3);
  @$pb.TagNumber(4)
  set notice($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasNotice() => $_has(3);
  @$pb.TagNumber(4)
  void clearNotice() => $_clearField(4);

  @$pb.TagNumber(5)
  BackendCapabilities get capabilities => $_getN(4);
  @$pb.TagNumber(5)
  set capabilities(BackendCapabilities value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasCapabilities() => $_has(4);
  @$pb.TagNumber(5)
  void clearCapabilities() => $_clearField(5);
  @$pb.TagNumber(5)
  BackendCapabilities ensureCapabilities() => $_ensure(4);

  @$pb.TagNumber(6)
  $core.String get model => $_getSZ(5);
  @$pb.TagNumber(6)
  set model($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasModel() => $_has(5);
  @$pb.TagNumber(6)
  void clearModel() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.String get permissionMode => $_getSZ(6);
  @$pb.TagNumber(7)
  set permissionMode($core.String value) => $_setString(6, value);
  @$pb.TagNumber(7)
  $core.bool hasPermissionMode() => $_has(6);
  @$pb.TagNumber(7)
  void clearPermissionMode() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.String get effort => $_getSZ(7);
  @$pb.TagNumber(8)
  set effort($core.String value) => $_setString(7, value);
  @$pb.TagNumber(8)
  $core.bool hasEffort() => $_has(7);
  @$pb.TagNumber(8)
  void clearEffort() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.String get error => $_getSZ(8);
  @$pb.TagNumber(9)
  set error($core.String value) => $_setString(8, value);
  @$pb.TagNumber(9)
  $core.bool hasError() => $_has(8);
  @$pb.TagNumber(9)
  void clearError() => $_clearField(9);
}

enum AttachClientMessage_Payload {
  hello,
  rawJson,
  control,
  permissionResponse,
  ping,
  notSet
}

class AttachClientMessage extends $pb.GeneratedMessage {
  factory AttachClientMessage({
    AttachHello? hello,
    $core.List<$core.int>? rawJson,
    AttachControl? control,
    AttachPermissionResponse? permissionResponse,
    AttachPing? ping,
  }) {
    final result = AttachClientMessage._();
    if (hello != null) result.hello = hello;
    if (rawJson != null) result.rawJson = rawJson;
    if (control != null) result.control = control;
    if (permissionResponse != null)
      result.permissionResponse = permissionResponse;
    if (ping != null) result.ping = ping;
    return result;
  }

  AttachClientMessage._();

  factory AttachClientMessage.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachClientMessage()..mergeFromBuffer(data, registry);
  factory AttachClientMessage.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachClientMessage()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, AttachClientMessage_Payload>
      _AttachClientMessage_PayloadByTag = {
    1: AttachClientMessage_Payload.hello,
    2: AttachClientMessage_Payload.rawJson,
    3: AttachClientMessage_Payload.control,
    4: AttachClientMessage_Payload.permissionResponse,
    5: AttachClientMessage_Payload.ping,
    0: AttachClientMessage_Payload.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AttachClientMessage',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: AttachClientMessage.$_createMessage)
    ..oo(0, [1, 2, 3, 4, 5])
    ..aOM<AttachHello>(1, _omitFieldNames ? '' : 'hello',
        subBuilder: AttachHello.$_createMessage)
    ..a<$core.List<$core.int>>(
        2, _omitFieldNames ? '' : 'rawJson', $pb.PbFieldType.OY)
    ..aOM<AttachControl>(3, _omitFieldNames ? '' : 'control',
        subBuilder: AttachControl.$_createMessage)
    ..aOM<AttachPermissionResponse>(
        4, _omitFieldNames ? '' : 'permissionResponse',
        subBuilder: AttachPermissionResponse.$_createMessage)
    ..aOM<AttachPing>(5, _omitFieldNames ? '' : 'ping',
        subBuilder: AttachPing.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachClientMessage clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachClientMessage copyWith(void Function(AttachClientMessage) updates) =>
      super.copyWith((message) => updates(message as AttachClientMessage))
          as AttachClientMessage;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core
      .Deprecated('Use AttachClientMessage() / AttachClientMessage.new instead')
  static AttachClientMessage create() => AttachClientMessage._();
  static $pb.GeneratedMessage $_createMessage() => AttachClientMessage._();
  @$core.override
  AttachClientMessage createEmptyInstance() => AttachClientMessage._();
  @$core.pragma('dart2js:noInline')
  static AttachClientMessage getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<AttachClientMessage>(
          AttachClientMessage.$_createMessage);
  static AttachClientMessage? _defaultInstance;

  @$pb.TagNumber(1)
  @$pb.TagNumber(2)
  @$pb.TagNumber(3)
  @$pb.TagNumber(4)
  @$pb.TagNumber(5)
  AttachClientMessage_Payload whichPayload() =>
      _AttachClientMessage_PayloadByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(1)
  @$pb.TagNumber(2)
  @$pb.TagNumber(3)
  @$pb.TagNumber(4)
  @$pb.TagNumber(5)
  void clearPayload() => $_clearField($_whichOneof(0));

  @$pb.TagNumber(1)
  AttachHello get hello => $_getN(0);
  @$pb.TagNumber(1)
  set hello(AttachHello value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasHello() => $_has(0);
  @$pb.TagNumber(1)
  void clearHello() => $_clearField(1);
  @$pb.TagNumber(1)
  AttachHello ensureHello() => $_ensure(0);

  /// Raw stream-json user message or backend-specific JSON line (zero loss).
  @$pb.TagNumber(2)
  $core.List<$core.int> get rawJson => $_getN(1);
  @$pb.TagNumber(2)
  set rawJson($core.List<$core.int> value) => $_setBytes(1, value);
  @$pb.TagNumber(2)
  $core.bool hasRawJson() => $_has(1);
  @$pb.TagNumber(2)
  void clearRawJson() => $_clearField(2);

  @$pb.TagNumber(3)
  AttachControl get control => $_getN(2);
  @$pb.TagNumber(3)
  set control(AttachControl value) => $_setField(3, value);
  @$pb.TagNumber(3)
  $core.bool hasControl() => $_has(2);
  @$pb.TagNumber(3)
  void clearControl() => $_clearField(3);
  @$pb.TagNumber(3)
  AttachControl ensureControl() => $_ensure(2);

  @$pb.TagNumber(4)
  AttachPermissionResponse get permissionResponse => $_getN(3);
  @$pb.TagNumber(4)
  set permissionResponse(AttachPermissionResponse value) =>
      $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasPermissionResponse() => $_has(3);
  @$pb.TagNumber(4)
  void clearPermissionResponse() => $_clearField(4);
  @$pb.TagNumber(4)
  AttachPermissionResponse ensurePermissionResponse() => $_ensure(3);

  @$pb.TagNumber(5)
  AttachPing get ping => $_getN(4);
  @$pb.TagNumber(5)
  set ping(AttachPing value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasPing() => $_has(4);
  @$pb.TagNumber(5)
  void clearPing() => $_clearField(5);
  @$pb.TagNumber(5)
  AttachPing ensurePing() => $_ensure(4);
}

class AttachHello extends $pb.GeneratedMessage {
  factory AttachHello({
    $core.String? ws,
    $core.String? tab,
    $fixnum.Int64? fromSeq,
    $fixnum.Int64? tailBytes,
    $core.String? deviceLabel,
    $core.int? protocol,
  }) {
    final result = AttachHello._();
    if (ws != null) result.ws = ws;
    if (tab != null) result.tab = tab;
    if (fromSeq != null) result.fromSeq = fromSeq;
    if (tailBytes != null) result.tailBytes = tailBytes;
    if (deviceLabel != null) result.deviceLabel = deviceLabel;
    if (protocol != null) result.protocol = protocol;
    return result;
  }

  AttachHello._();

  factory AttachHello.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachHello()..mergeFromBuffer(data, registry);
  factory AttachHello.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachHello()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AttachHello',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: AttachHello.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'tab')
    ..a<$fixnum.Int64>(3, _omitFieldNames ? '' : 'fromSeq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aInt64(4, _omitFieldNames ? '' : 'tailBytes')
    ..aOS(5, _omitFieldNames ? '' : 'deviceLabel')
    ..aI(6, _omitFieldNames ? '' : 'protocol')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachHello clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachHello copyWith(void Function(AttachHello) updates) =>
      super.copyWith((message) => updates(message as AttachHello))
          as AttachHello;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use AttachHello() / AttachHello.new instead')
  static AttachHello create() => AttachHello._();
  static $pb.GeneratedMessage $_createMessage() => AttachHello._();
  @$core.override
  AttachHello createEmptyInstance() => AttachHello._();
  @$core.pragma('dart2js:noInline')
  static AttachHello getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<AttachHello>(
          AttachHello.$_createMessage);
  static AttachHello? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get tab => $_getSZ(1);
  @$pb.TagNumber(2)
  set tab($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTab() => $_has(1);
  @$pb.TagNumber(2)
  void clearTab() => $_clearField(2);

  @$pb.TagNumber(3)
  $fixnum.Int64 get fromSeq => $_getI64(2);
  @$pb.TagNumber(3)
  set fromSeq($fixnum.Int64 value) => $_setInt64(2, value);
  @$pb.TagNumber(3)
  $core.bool hasFromSeq() => $_has(2);
  @$pb.TagNumber(3)
  void clearFromSeq() => $_clearField(3);

  @$pb.TagNumber(4)
  $fixnum.Int64 get tailBytes => $_getI64(3);
  @$pb.TagNumber(4)
  set tailBytes($fixnum.Int64 value) => $_setInt64(3, value);
  @$pb.TagNumber(4)
  $core.bool hasTailBytes() => $_has(3);
  @$pb.TagNumber(4)
  void clearTailBytes() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get deviceLabel => $_getSZ(4);
  @$pb.TagNumber(5)
  set deviceLabel($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasDeviceLabel() => $_has(4);
  @$pb.TagNumber(5)
  void clearDeviceLabel() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.int get protocol => $_getIZ(5);
  @$pb.TagNumber(6)
  set protocol($core.int value) => $_setSignedInt32(5, value);
  @$pb.TagNumber(6)
  $core.bool hasProtocol() => $_has(5);
  @$pb.TagNumber(6)
  void clearProtocol() => $_clearField(6);
}

class AttachControl extends $pb.GeneratedMessage {
  factory AttachControl({
    $core.String? requestId,
    $core.String? subtype,
    $core.String? model,
    $core.String? permissionMode,
    $core.String? effort,
    $core.bool? sendNow,
    $core.String? messageUuid,
    $core.List<$core.int>? paramsJson,
  }) {
    final result = AttachControl._();
    if (requestId != null) result.requestId = requestId;
    if (subtype != null) result.subtype = subtype;
    if (model != null) result.model = model;
    if (permissionMode != null) result.permissionMode = permissionMode;
    if (effort != null) result.effort = effort;
    if (sendNow != null) result.sendNow = sendNow;
    if (messageUuid != null) result.messageUuid = messageUuid;
    if (paramsJson != null) result.paramsJson = paramsJson;
    return result;
  }

  AttachControl._();

  factory AttachControl.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachControl()..mergeFromBuffer(data, registry);
  factory AttachControl.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachControl()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AttachControl',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: AttachControl.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'requestId')
    ..aOS(2, _omitFieldNames ? '' : 'subtype')
    ..aOS(3, _omitFieldNames ? '' : 'model')
    ..aOS(4, _omitFieldNames ? '' : 'permissionMode')
    ..aOS(5, _omitFieldNames ? '' : 'effort')
    ..aOB(6, _omitFieldNames ? '' : 'sendNow')
    ..aOS(7, _omitFieldNames ? '' : 'messageUuid')
    ..a<$core.List<$core.int>>(
        8, _omitFieldNames ? '' : 'paramsJson', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachControl clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachControl copyWith(void Function(AttachControl) updates) =>
      super.copyWith((message) => updates(message as AttachControl))
          as AttachControl;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use AttachControl() / AttachControl.new instead')
  static AttachControl create() => AttachControl._();
  static $pb.GeneratedMessage $_createMessage() => AttachControl._();
  @$core.override
  AttachControl createEmptyInstance() => AttachControl._();
  @$core.pragma('dart2js:noInline')
  static AttachControl getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<AttachControl>(
          AttachControl.$_createMessage);
  static AttachControl? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get requestId => $_getSZ(0);
  @$pb.TagNumber(1)
  set requestId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasRequestId() => $_has(0);
  @$pb.TagNumber(1)
  void clearRequestId() => $_clearField(1);

  /// Control subtype, e.g. "set_model", "set_permission_mode", "set_effort",
  /// "interrupt", "send_now", "switch_backend", "sleep", "wake".
  @$pb.TagNumber(2)
  $core.String get subtype => $_getSZ(1);
  @$pb.TagNumber(2)
  set subtype($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasSubtype() => $_has(1);
  @$pb.TagNumber(2)
  void clearSubtype() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get model => $_getSZ(2);
  @$pb.TagNumber(3)
  set model($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasModel() => $_has(2);
  @$pb.TagNumber(3)
  void clearModel() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get permissionMode => $_getSZ(3);
  @$pb.TagNumber(4)
  set permissionMode($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasPermissionMode() => $_has(3);
  @$pb.TagNumber(4)
  void clearPermissionMode() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get effort => $_getSZ(4);
  @$pb.TagNumber(5)
  set effort($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasEffort() => $_has(4);
  @$pb.TagNumber(5)
  void clearEffort() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.bool get sendNow => $_getBF(5);
  @$pb.TagNumber(6)
  set sendNow($core.bool value) => $_setBool(5, value);
  @$pb.TagNumber(6)
  $core.bool hasSendNow() => $_has(5);
  @$pb.TagNumber(6)
  void clearSendNow() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.String get messageUuid => $_getSZ(6);
  @$pb.TagNumber(7)
  set messageUuid($core.String value) => $_setString(6, value);
  @$pb.TagNumber(7)
  $core.bool hasMessageUuid() => $_has(6);
  @$pb.TagNumber(7)
  void clearMessageUuid() => $_clearField(7);

  /// Optional extra JSON parameters for forward-compatible controls.
  @$pb.TagNumber(8)
  $core.List<$core.int> get paramsJson => $_getN(7);
  @$pb.TagNumber(8)
  set paramsJson($core.List<$core.int> value) => $_setBytes(7, value);
  @$pb.TagNumber(8)
  $core.bool hasParamsJson() => $_has(7);
  @$pb.TagNumber(8)
  void clearParamsJson() => $_clearField(8);
}

class AttachPermissionResponse extends $pb.GeneratedMessage {
  factory AttachPermissionResponse({
    $core.String? requestId,
    $core.bool? allow,
    $core.String? behavior,
    $core.String? message,
    $core.List<$core.int>? updatedInputJson,
    $core.List<$core.int>? updatedPermissionsJson,
  }) {
    final result = AttachPermissionResponse._();
    if (requestId != null) result.requestId = requestId;
    if (allow != null) result.allow = allow;
    if (behavior != null) result.behavior = behavior;
    if (message != null) result.message = message;
    if (updatedInputJson != null) result.updatedInputJson = updatedInputJson;
    if (updatedPermissionsJson != null)
      result.updatedPermissionsJson = updatedPermissionsJson;
    return result;
  }

  AttachPermissionResponse._();

  factory AttachPermissionResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachPermissionResponse()..mergeFromBuffer(data, registry);
  factory AttachPermissionResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachPermissionResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AttachPermissionResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: AttachPermissionResponse.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'requestId')
    ..aOB(2, _omitFieldNames ? '' : 'allow')
    ..aOS(3, _omitFieldNames ? '' : 'behavior')
    ..aOS(4, _omitFieldNames ? '' : 'message')
    ..a<$core.List<$core.int>>(
        5, _omitFieldNames ? '' : 'updatedInputJson', $pb.PbFieldType.OY)
    ..a<$core.List<$core.int>>(
        6, _omitFieldNames ? '' : 'updatedPermissionsJson', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachPermissionResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachPermissionResponse copyWith(
          void Function(AttachPermissionResponse) updates) =>
      super.copyWith((message) => updates(message as AttachPermissionResponse))
          as AttachPermissionResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use AttachPermissionResponse() / AttachPermissionResponse.new instead')
  static AttachPermissionResponse create() => AttachPermissionResponse._();
  static $pb.GeneratedMessage $_createMessage() => AttachPermissionResponse._();
  @$core.override
  AttachPermissionResponse createEmptyInstance() =>
      AttachPermissionResponse._();
  @$core.pragma('dart2js:noInline')
  static AttachPermissionResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<AttachPermissionResponse>(
          AttachPermissionResponse.$_createMessage);
  static AttachPermissionResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get requestId => $_getSZ(0);
  @$pb.TagNumber(1)
  set requestId($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasRequestId() => $_has(0);
  @$pb.TagNumber(1)
  void clearRequestId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.bool get allow => $_getBF(1);
  @$pb.TagNumber(2)
  set allow($core.bool value) => $_setBool(1, value);
  @$pb.TagNumber(2)
  $core.bool hasAllow() => $_has(1);
  @$pb.TagNumber(2)
  void clearAllow() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get behavior => $_getSZ(2);
  @$pb.TagNumber(3)
  set behavior($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasBehavior() => $_has(2);
  @$pb.TagNumber(3)
  void clearBehavior() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get message => $_getSZ(3);
  @$pb.TagNumber(4)
  set message($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasMessage() => $_has(3);
  @$pb.TagNumber(4)
  void clearMessage() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.List<$core.int> get updatedInputJson => $_getN(4);
  @$pb.TagNumber(5)
  set updatedInputJson($core.List<$core.int> value) => $_setBytes(4, value);
  @$pb.TagNumber(5)
  $core.bool hasUpdatedInputJson() => $_has(4);
  @$pb.TagNumber(5)
  void clearUpdatedInputJson() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.List<$core.int> get updatedPermissionsJson => $_getN(5);
  @$pb.TagNumber(6)
  set updatedPermissionsJson($core.List<$core.int> value) =>
      $_setBytes(5, value);
  @$pb.TagNumber(6)
  $core.bool hasUpdatedPermissionsJson() => $_has(5);
  @$pb.TagNumber(6)
  void clearUpdatedPermissionsJson() => $_clearField(6);
}

class AttachPing extends $pb.GeneratedMessage {
  factory AttachPing({
    $fixnum.Int64? timestampMs,
  }) {
    final result = AttachPing._();
    if (timestampMs != null) result.timestampMs = timestampMs;
    return result;
  }

  AttachPing._();

  factory AttachPing.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachPing()..mergeFromBuffer(data, registry);
  factory AttachPing.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachPing()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AttachPing',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: AttachPing.$_createMessage)
    ..aInt64(1, _omitFieldNames ? '' : 'timestampMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachPing clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachPing copyWith(void Function(AttachPing) updates) =>
      super.copyWith((message) => updates(message as AttachPing)) as AttachPing;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use AttachPing() / AttachPing.new instead')
  static AttachPing create() => AttachPing._();
  static $pb.GeneratedMessage $_createMessage() => AttachPing._();
  @$core.override
  AttachPing createEmptyInstance() => AttachPing._();
  @$core.pragma('dart2js:noInline')
  static AttachPing getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<AttachPing>(AttachPing.$_createMessage);
  static AttachPing? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get timestampMs => $_getI64(0);
  @$pb.TagNumber(1)
  set timestampMs($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasTimestampMs() => $_has(0);
  @$pb.TagNumber(1)
  void clearTimestampMs() => $_clearField(1);
}

enum AttachServerMessage_Payload { rawJson, relayEvent, pong, notSet }

class AttachServerMessage extends $pb.GeneratedMessage {
  factory AttachServerMessage({
    $fixnum.Int64? seq,
    $fixnum.Int64? timestampMs,
    $core.List<$core.int>? rawJson,
    RelayEvent? relayEvent,
    AttachPong? pong,
  }) {
    final result = AttachServerMessage._();
    if (seq != null) result.seq = seq;
    if (timestampMs != null) result.timestampMs = timestampMs;
    if (rawJson != null) result.rawJson = rawJson;
    if (relayEvent != null) result.relayEvent = relayEvent;
    if (pong != null) result.pong = pong;
    return result;
  }

  AttachServerMessage._();

  factory AttachServerMessage.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachServerMessage()..mergeFromBuffer(data, registry);
  factory AttachServerMessage.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachServerMessage()..mergeFromJson(json, registry);

  static const $core.Map<$core.int, AttachServerMessage_Payload>
      _AttachServerMessage_PayloadByTag = {
    3: AttachServerMessage_Payload.rawJson,
    4: AttachServerMessage_Payload.relayEvent,
    5: AttachServerMessage_Payload.pong,
    0: AttachServerMessage_Payload.notSet
  };
  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AttachServerMessage',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: AttachServerMessage.$_createMessage)
    ..oo(0, [3, 4, 5])
    ..a<$fixnum.Int64>(1, _omitFieldNames ? '' : 'seq', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aInt64(2, _omitFieldNames ? '' : 'timestampMs')
    ..a<$core.List<$core.int>>(
        3, _omitFieldNames ? '' : 'rawJson', $pb.PbFieldType.OY)
    ..aOM<RelayEvent>(4, _omitFieldNames ? '' : 'relayEvent',
        subBuilder: RelayEvent.$_createMessage)
    ..aOM<AttachPong>(5, _omitFieldNames ? '' : 'pong',
        subBuilder: AttachPong.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachServerMessage clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachServerMessage copyWith(void Function(AttachServerMessage) updates) =>
      super.copyWith((message) => updates(message as AttachServerMessage))
          as AttachServerMessage;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core
      .Deprecated('Use AttachServerMessage() / AttachServerMessage.new instead')
  static AttachServerMessage create() => AttachServerMessage._();
  static $pb.GeneratedMessage $_createMessage() => AttachServerMessage._();
  @$core.override
  AttachServerMessage createEmptyInstance() => AttachServerMessage._();
  @$core.pragma('dart2js:noInline')
  static AttachServerMessage getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<AttachServerMessage>(
          AttachServerMessage.$_createMessage);
  static AttachServerMessage? _defaultInstance;

  @$pb.TagNumber(3)
  @$pb.TagNumber(4)
  @$pb.TagNumber(5)
  AttachServerMessage_Payload whichPayload() =>
      _AttachServerMessage_PayloadByTag[$_whichOneof(0)]!;
  @$pb.TagNumber(3)
  @$pb.TagNumber(4)
  @$pb.TagNumber(5)
  void clearPayload() => $_clearField($_whichOneof(0));

  /// 0 for ephemeral relay banners; >0 for sequenced event-log envelopes.
  @$pb.TagNumber(1)
  $fixnum.Int64 get seq => $_getI64(0);
  @$pb.TagNumber(1)
  set seq($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSeq() => $_has(0);
  @$pb.TagNumber(1)
  void clearSeq() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get timestampMs => $_getI64(1);
  @$pb.TagNumber(2)
  set timestampMs($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTimestampMs() => $_has(1);
  @$pb.TagNumber(2)
  void clearTimestampMs() => $_clearField(2);

  /// Raw stream-json or translated ACP JSON event (zero loss).
  @$pb.TagNumber(3)
  $core.List<$core.int> get rawJson => $_getN(2);
  @$pb.TagNumber(3)
  set rawJson($core.List<$core.int> value) => $_setBytes(2, value);
  @$pb.TagNumber(3)
  $core.bool hasRawJson() => $_has(2);
  @$pb.TagNumber(3)
  void clearRawJson() => $_clearField(3);

  @$pb.TagNumber(4)
  RelayEvent get relayEvent => $_getN(3);
  @$pb.TagNumber(4)
  set relayEvent(RelayEvent value) => $_setField(4, value);
  @$pb.TagNumber(4)
  $core.bool hasRelayEvent() => $_has(3);
  @$pb.TagNumber(4)
  void clearRelayEvent() => $_clearField(4);
  @$pb.TagNumber(4)
  RelayEvent ensureRelayEvent() => $_ensure(3);

  @$pb.TagNumber(5)
  AttachPong get pong => $_getN(4);
  @$pb.TagNumber(5)
  set pong(AttachPong value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasPong() => $_has(4);
  @$pb.TagNumber(5)
  void clearPong() => $_clearField(5);
  @$pb.TagNumber(5)
  AttachPong ensurePong() => $_ensure(4);
}

class RelayEvent extends $pb.GeneratedMessage {
  factory RelayEvent({
    $core.String? relayType,
    $core.String? backend,
    $core.String? reason,
    $core.String? requestId,
    BackendCapabilities? capabilities,
    $core.List<$core.int>? detailJson,
  }) {
    final result = RelayEvent._();
    if (relayType != null) result.relayType = relayType;
    if (backend != null) result.backend = backend;
    if (reason != null) result.reason = reason;
    if (requestId != null) result.requestId = requestId;
    if (capabilities != null) result.capabilities = capabilities;
    if (detailJson != null) result.detailJson = detailJson;
    return result;
  }

  RelayEvent._();

  factory RelayEvent.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RelayEvent()..mergeFromBuffer(data, registry);
  factory RelayEvent.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      RelayEvent()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'RelayEvent',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: RelayEvent.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'relayType')
    ..aOS(2, _omitFieldNames ? '' : 'backend')
    ..aOS(3, _omitFieldNames ? '' : 'reason')
    ..aOS(4, _omitFieldNames ? '' : 'requestId')
    ..aOM<BackendCapabilities>(5, _omitFieldNames ? '' : 'capabilities',
        subBuilder: BackendCapabilities.$_createMessage)
    ..a<$core.List<$core.int>>(
        6, _omitFieldNames ? '' : 'detailJson', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RelayEvent clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  RelayEvent copyWith(void Function(RelayEvent) updates) =>
      super.copyWith((message) => updates(message as RelayEvent)) as RelayEvent;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use RelayEvent() / RelayEvent.new instead')
  static RelayEvent create() => RelayEvent._();
  static $pb.GeneratedMessage $_createMessage() => RelayEvent._();
  @$core.override
  RelayEvent createEmptyInstance() => RelayEvent._();
  @$core.pragma('dart2js:noInline')
  static RelayEvent getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<RelayEvent>(RelayEvent.$_createMessage);
  static RelayEvent? _defaultInstance;

  /// Relay event name, e.g. "backend_info", "backend_switched", "switch_failed",
  /// "status", "rejected", "exited", "sleeping", "waking".
  @$pb.TagNumber(1)
  $core.String get relayType => $_getSZ(0);
  @$pb.TagNumber(1)
  set relayType($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasRelayType() => $_has(0);
  @$pb.TagNumber(1)
  void clearRelayType() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get backend => $_getSZ(1);
  @$pb.TagNumber(2)
  set backend($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasBackend() => $_has(1);
  @$pb.TagNumber(2)
  void clearBackend() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get reason => $_getSZ(2);
  @$pb.TagNumber(3)
  set reason($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasReason() => $_has(2);
  @$pb.TagNumber(3)
  void clearReason() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get requestId => $_getSZ(3);
  @$pb.TagNumber(4)
  set requestId($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasRequestId() => $_has(3);
  @$pb.TagNumber(4)
  void clearRequestId() => $_clearField(4);

  @$pb.TagNumber(5)
  BackendCapabilities get capabilities => $_getN(4);
  @$pb.TagNumber(5)
  set capabilities(BackendCapabilities value) => $_setField(5, value);
  @$pb.TagNumber(5)
  $core.bool hasCapabilities() => $_has(4);
  @$pb.TagNumber(5)
  void clearCapabilities() => $_clearField(5);
  @$pb.TagNumber(5)
  BackendCapabilities ensureCapabilities() => $_ensure(4);

  /// Full JSON body of the relay event for forward-compatible fields.
  @$pb.TagNumber(6)
  $core.List<$core.int> get detailJson => $_getN(5);
  @$pb.TagNumber(6)
  set detailJson($core.List<$core.int> value) => $_setBytes(5, value);
  @$pb.TagNumber(6)
  $core.bool hasDetailJson() => $_has(5);
  @$pb.TagNumber(6)
  void clearDetailJson() => $_clearField(6);
}

class AttachPong extends $pb.GeneratedMessage {
  factory AttachPong({
    $fixnum.Int64? timestampMs,
  }) {
    final result = AttachPong._();
    if (timestampMs != null) result.timestampMs = timestampMs;
    return result;
  }

  AttachPong._();

  factory AttachPong.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachPong()..mergeFromBuffer(data, registry);
  factory AttachPong.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      AttachPong()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'AttachPong',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: AttachPong.$_createMessage)
    ..aInt64(1, _omitFieldNames ? '' : 'timestampMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachPong clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  AttachPong copyWith(void Function(AttachPong) updates) =>
      super.copyWith((message) => updates(message as AttachPong)) as AttachPong;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use AttachPong() / AttachPong.new instead')
  static AttachPong create() => AttachPong._();
  static $pb.GeneratedMessage $_createMessage() => AttachPong._();
  @$core.override
  AttachPong createEmptyInstance() => AttachPong._();
  @$core.pragma('dart2js:noInline')
  static AttachPong getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<AttachPong>(AttachPong.$_createMessage);
  static AttachPong? _defaultInstance;

  @$pb.TagNumber(1)
  $fixnum.Int64 get timestampMs => $_getI64(0);
  @$pb.TagNumber(1)
  set timestampMs($fixnum.Int64 value) => $_setInt64(0, value);
  @$pb.TagNumber(1)
  $core.bool hasTimestampMs() => $_has(0);
  @$pb.TagNumber(1)
  void clearTimestampMs() => $_clearField(1);
}

class GetHistoryRequest extends $pb.GeneratedMessage {
  factory GetHistoryRequest({
    $core.String? ws,
    $core.String? tab,
    $core.String? session,
    $core.String? verb,
    $core.int? tail,
    $core.int? limit,
    $core.String? beforeId,
    $core.String? afterId,
    $core.String? jumpId,
    $core.int? around,
  }) {
    final result = GetHistoryRequest._();
    if (ws != null) result.ws = ws;
    if (tab != null) result.tab = tab;
    if (session != null) result.session = session;
    if (verb != null) result.verb = verb;
    if (tail != null) result.tail = tail;
    if (limit != null) result.limit = limit;
    if (beforeId != null) result.beforeId = beforeId;
    if (afterId != null) result.afterId = afterId;
    if (jumpId != null) result.jumpId = jumpId;
    if (around != null) result.around = around;
    return result;
  }

  GetHistoryRequest._();

  factory GetHistoryRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GetHistoryRequest()..mergeFromBuffer(data, registry);
  factory GetHistoryRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GetHistoryRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GetHistoryRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: GetHistoryRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'tab')
    ..aOS(3, _omitFieldNames ? '' : 'session')
    ..aOS(4, _omitFieldNames ? '' : 'verb')
    ..aI(5, _omitFieldNames ? '' : 'tail')
    ..aI(6, _omitFieldNames ? '' : 'limit')
    ..aOS(7, _omitFieldNames ? '' : 'beforeId')
    ..aOS(8, _omitFieldNames ? '' : 'afterId')
    ..aOS(9, _omitFieldNames ? '' : 'jumpId')
    ..aI(10, _omitFieldNames ? '' : 'around')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GetHistoryRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GetHistoryRequest copyWith(void Function(GetHistoryRequest) updates) =>
      super.copyWith((message) => updates(message as GetHistoryRequest))
          as GetHistoryRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use GetHistoryRequest() / GetHistoryRequest.new instead')
  static GetHistoryRequest create() => GetHistoryRequest._();
  static $pb.GeneratedMessage $_createMessage() => GetHistoryRequest._();
  @$core.override
  GetHistoryRequest createEmptyInstance() => GetHistoryRequest._();
  @$core.pragma('dart2js:noInline')
  static GetHistoryRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<GetHistoryRequest>(
          GetHistoryRequest.$_createMessage);
  static GetHistoryRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get tab => $_getSZ(1);
  @$pb.TagNumber(2)
  set tab($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTab() => $_has(1);
  @$pb.TagNumber(2)
  void clearTab() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get session => $_getSZ(2);
  @$pb.TagNumber(3)
  set session($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasSession() => $_has(2);
  @$pb.TagNumber(3)
  void clearSession() => $_clearField(3);

  /// History verb: "open", "page", "jump", "prompts", or "changes".
  @$pb.TagNumber(4)
  $core.String get verb => $_getSZ(3);
  @$pb.TagNumber(4)
  set verb($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasVerb() => $_has(3);
  @$pb.TagNumber(4)
  void clearVerb() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.int get tail => $_getIZ(4);
  @$pb.TagNumber(5)
  set tail($core.int value) => $_setSignedInt32(4, value);
  @$pb.TagNumber(5)
  $core.bool hasTail() => $_has(4);
  @$pb.TagNumber(5)
  void clearTail() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.int get limit => $_getIZ(5);
  @$pb.TagNumber(6)
  set limit($core.int value) => $_setSignedInt32(5, value);
  @$pb.TagNumber(6)
  $core.bool hasLimit() => $_has(5);
  @$pb.TagNumber(6)
  void clearLimit() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.String get beforeId => $_getSZ(6);
  @$pb.TagNumber(7)
  set beforeId($core.String value) => $_setString(6, value);
  @$pb.TagNumber(7)
  $core.bool hasBeforeId() => $_has(6);
  @$pb.TagNumber(7)
  void clearBeforeId() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.String get afterId => $_getSZ(7);
  @$pb.TagNumber(8)
  set afterId($core.String value) => $_setString(7, value);
  @$pb.TagNumber(8)
  $core.bool hasAfterId() => $_has(7);
  @$pb.TagNumber(8)
  void clearAfterId() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.String get jumpId => $_getSZ(8);
  @$pb.TagNumber(9)
  set jumpId($core.String value) => $_setString(8, value);
  @$pb.TagNumber(9)
  $core.bool hasJumpId() => $_has(8);
  @$pb.TagNumber(9)
  void clearJumpId() => $_clearField(9);

  @$pb.TagNumber(10)
  $core.int get around => $_getIZ(9);
  @$pb.TagNumber(10)
  set around($core.int value) => $_setSignedInt32(9, value);
  @$pb.TagNumber(10)
  $core.bool hasAround() => $_has(9);
  @$pb.TagNumber(10)
  void clearAround() => $_clearField(10);
}

class GetHistoryResponse extends $pb.GeneratedMessage {
  factory GetHistoryResponse({
    $core.String? session,
    $fixnum.Int64? generation,
    $core.bool? hasMoreBefore,
    $core.bool? hasMoreAfter,
    $core.Iterable<$core.List<$core.int>>? entriesJson,
    $core.List<$core.int>? metaJson,
  }) {
    final result = GetHistoryResponse._();
    if (session != null) result.session = session;
    if (generation != null) result.generation = generation;
    if (hasMoreBefore != null) result.hasMoreBefore = hasMoreBefore;
    if (hasMoreAfter != null) result.hasMoreAfter = hasMoreAfter;
    if (entriesJson != null) result.entriesJson.addAll(entriesJson);
    if (metaJson != null) result.metaJson = metaJson;
    return result;
  }

  GetHistoryResponse._();

  factory GetHistoryResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GetHistoryResponse()..mergeFromBuffer(data, registry);
  factory GetHistoryResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      GetHistoryResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'GetHistoryResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: GetHistoryResponse.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'session')
    ..a<$fixnum.Int64>(
        2, _omitFieldNames ? '' : 'generation', $pb.PbFieldType.OU6,
        defaultOrMaker: $fixnum.Int64.ZERO)
    ..aOB(3, _omitFieldNames ? '' : 'hasMoreBefore')
    ..aOB(4, _omitFieldNames ? '' : 'hasMoreAfter')
    ..p<$core.List<$core.int>>(
        5, _omitFieldNames ? '' : 'entriesJson', $pb.PbFieldType.PY)
    ..a<$core.List<$core.int>>(
        6, _omitFieldNames ? '' : 'metaJson', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GetHistoryResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  GetHistoryResponse copyWith(void Function(GetHistoryResponse) updates) =>
      super.copyWith((message) => updates(message as GetHistoryResponse))
          as GetHistoryResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use GetHistoryResponse() / GetHistoryResponse.new instead')
  static GetHistoryResponse create() => GetHistoryResponse._();
  static $pb.GeneratedMessage $_createMessage() => GetHistoryResponse._();
  @$core.override
  GetHistoryResponse createEmptyInstance() => GetHistoryResponse._();
  @$core.pragma('dart2js:noInline')
  static GetHistoryResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<GetHistoryResponse>(
          GetHistoryResponse.$_createMessage);
  static GetHistoryResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get session => $_getSZ(0);
  @$pb.TagNumber(1)
  set session($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasSession() => $_has(0);
  @$pb.TagNumber(1)
  void clearSession() => $_clearField(1);

  @$pb.TagNumber(2)
  $fixnum.Int64 get generation => $_getI64(1);
  @$pb.TagNumber(2)
  set generation($fixnum.Int64 value) => $_setInt64(1, value);
  @$pb.TagNumber(2)
  $core.bool hasGeneration() => $_has(1);
  @$pb.TagNumber(2)
  void clearGeneration() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.bool get hasMoreBefore => $_getBF(2);
  @$pb.TagNumber(3)
  set hasMoreBefore($core.bool value) => $_setBool(2, value);
  @$pb.TagNumber(3)
  $core.bool hasHasMoreBefore() => $_has(2);
  @$pb.TagNumber(3)
  void clearHasMoreBefore() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.bool get hasMoreAfter => $_getBF(3);
  @$pb.TagNumber(4)
  set hasMoreAfter($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasHasMoreAfter() => $_has(3);
  @$pb.TagNumber(4)
  void clearHasMoreAfter() => $_clearField(4);

  @$pb.TagNumber(5)
  $pb.PbList<$core.List<$core.int>> get entriesJson => $_getList(4);

  @$pb.TagNumber(6)
  $core.List<$core.int> get metaJson => $_getN(5);
  @$pb.TagNumber(6)
  set metaJson($core.List<$core.int> value) => $_setBytes(5, value);
  @$pb.TagNumber(6)
  $core.bool hasMetaJson() => $_has(5);
  @$pb.TagNumber(6)
  void clearMetaJson() => $_clearField(6);
}

class SearchRequest extends $pb.GeneratedMessage {
  factory SearchRequest({
    $core.String? ws,
    $core.String? query,
    $core.int? limit,
  }) {
    final result = SearchRequest._();
    if (ws != null) result.ws = ws;
    if (query != null) result.query = query;
    if (limit != null) result.limit = limit;
    return result;
  }

  SearchRequest._();

  factory SearchRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SearchRequest()..mergeFromBuffer(data, registry);
  factory SearchRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SearchRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SearchRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: SearchRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'query')
    ..aI(3, _omitFieldNames ? '' : 'limit')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SearchRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SearchRequest copyWith(void Function(SearchRequest) updates) =>
      super.copyWith((message) => updates(message as SearchRequest))
          as SearchRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SearchRequest() / SearchRequest.new instead')
  static SearchRequest create() => SearchRequest._();
  static $pb.GeneratedMessage $_createMessage() => SearchRequest._();
  @$core.override
  SearchRequest createEmptyInstance() => SearchRequest._();
  @$core.pragma('dart2js:noInline')
  static SearchRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<SearchRequest>(
          SearchRequest.$_createMessage);
  static SearchRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get query => $_getSZ(1);
  @$pb.TagNumber(2)
  set query($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasQuery() => $_has(1);
  @$pb.TagNumber(2)
  void clearQuery() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get limit => $_getIZ(2);
  @$pb.TagNumber(3)
  set limit($core.int value) => $_setSignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasLimit() => $_has(2);
  @$pb.TagNumber(3)
  void clearLimit() => $_clearField(3);
}

class MatchSpan extends $pb.GeneratedMessage {
  factory MatchSpan({
    $core.int? start,
    $core.int? end,
  }) {
    final result = MatchSpan._();
    if (start != null) result.start = start;
    if (end != null) result.end = end;
    return result;
  }

  MatchSpan._();

  factory MatchSpan.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      MatchSpan()..mergeFromBuffer(data, registry);
  factory MatchSpan.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      MatchSpan()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'MatchSpan',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: MatchSpan.$_createMessage)
    ..aI(1, _omitFieldNames ? '' : 'start')
    ..aI(2, _omitFieldNames ? '' : 'end')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MatchSpan clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  MatchSpan copyWith(void Function(MatchSpan) updates) =>
      super.copyWith((message) => updates(message as MatchSpan)) as MatchSpan;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use MatchSpan() / MatchSpan.new instead')
  static MatchSpan create() => MatchSpan._();
  static $pb.GeneratedMessage $_createMessage() => MatchSpan._();
  @$core.override
  MatchSpan createEmptyInstance() => MatchSpan._();
  @$core.pragma('dart2js:noInline')
  static MatchSpan getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<MatchSpan>(MatchSpan.$_createMessage);
  static MatchSpan? _defaultInstance;

  @$pb.TagNumber(1)
  $core.int get start => $_getIZ(0);
  @$pb.TagNumber(1)
  set start($core.int value) => $_setSignedInt32(0, value);
  @$pb.TagNumber(1)
  $core.bool hasStart() => $_has(0);
  @$pb.TagNumber(1)
  void clearStart() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.int get end => $_getIZ(1);
  @$pb.TagNumber(2)
  set end($core.int value) => $_setSignedInt32(1, value);
  @$pb.TagNumber(2)
  $core.bool hasEnd() => $_has(1);
  @$pb.TagNumber(2)
  void clearEnd() => $_clearField(2);
}

class SearchHit extends $pb.GeneratedMessage {
  factory SearchHit({
    $core.String? ws,
    $core.String? wsName,
    $core.String? project,
    $core.String? projectName,
    $core.String? tab,
    $core.String? tabName,
    $core.String? session,
    $core.String? model,
    $core.String? path,
    $core.String? uuid,
    $core.String? role,
    $core.String? time,
    $core.String? snippet,
    $core.Iterable<MatchSpan>? matches,
  }) {
    final result = SearchHit._();
    if (ws != null) result.ws = ws;
    if (wsName != null) result.wsName = wsName;
    if (project != null) result.project = project;
    if (projectName != null) result.projectName = projectName;
    if (tab != null) result.tab = tab;
    if (tabName != null) result.tabName = tabName;
    if (session != null) result.session = session;
    if (model != null) result.model = model;
    if (path != null) result.path = path;
    if (uuid != null) result.uuid = uuid;
    if (role != null) result.role = role;
    if (time != null) result.time = time;
    if (snippet != null) result.snippet = snippet;
    if (matches != null) result.matches.addAll(matches);
    return result;
  }

  SearchHit._();

  factory SearchHit.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SearchHit()..mergeFromBuffer(data, registry);
  factory SearchHit.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SearchHit()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SearchHit',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: SearchHit.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'wsName')
    ..aOS(3, _omitFieldNames ? '' : 'project')
    ..aOS(4, _omitFieldNames ? '' : 'projectName')
    ..aOS(5, _omitFieldNames ? '' : 'tab')
    ..aOS(6, _omitFieldNames ? '' : 'tabName')
    ..aOS(7, _omitFieldNames ? '' : 'session')
    ..aOS(8, _omitFieldNames ? '' : 'model')
    ..aOS(9, _omitFieldNames ? '' : 'path')
    ..aOS(10, _omitFieldNames ? '' : 'uuid')
    ..aOS(11, _omitFieldNames ? '' : 'role')
    ..aOS(12, _omitFieldNames ? '' : 'time')
    ..aOS(13, _omitFieldNames ? '' : 'snippet')
    ..pPM<MatchSpan>(14, _omitFieldNames ? '' : 'matches',
        subBuilder: MatchSpan.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SearchHit clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SearchHit copyWith(void Function(SearchHit) updates) =>
      super.copyWith((message) => updates(message as SearchHit)) as SearchHit;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SearchHit() / SearchHit.new instead')
  static SearchHit create() => SearchHit._();
  static $pb.GeneratedMessage $_createMessage() => SearchHit._();
  @$core.override
  SearchHit createEmptyInstance() => SearchHit._();
  @$core.pragma('dart2js:noInline')
  static SearchHit getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<SearchHit>(SearchHit.$_createMessage);
  static SearchHit? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get wsName => $_getSZ(1);
  @$pb.TagNumber(2)
  set wsName($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasWsName() => $_has(1);
  @$pb.TagNumber(2)
  void clearWsName() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get project => $_getSZ(2);
  @$pb.TagNumber(3)
  set project($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasProject() => $_has(2);
  @$pb.TagNumber(3)
  void clearProject() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get projectName => $_getSZ(3);
  @$pb.TagNumber(4)
  set projectName($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasProjectName() => $_has(3);
  @$pb.TagNumber(4)
  void clearProjectName() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get tab => $_getSZ(4);
  @$pb.TagNumber(5)
  set tab($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasTab() => $_has(4);
  @$pb.TagNumber(5)
  void clearTab() => $_clearField(5);

  @$pb.TagNumber(6)
  $core.String get tabName => $_getSZ(5);
  @$pb.TagNumber(6)
  set tabName($core.String value) => $_setString(5, value);
  @$pb.TagNumber(6)
  $core.bool hasTabName() => $_has(5);
  @$pb.TagNumber(6)
  void clearTabName() => $_clearField(6);

  @$pb.TagNumber(7)
  $core.String get session => $_getSZ(6);
  @$pb.TagNumber(7)
  set session($core.String value) => $_setString(6, value);
  @$pb.TagNumber(7)
  $core.bool hasSession() => $_has(6);
  @$pb.TagNumber(7)
  void clearSession() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.String get model => $_getSZ(7);
  @$pb.TagNumber(8)
  set model($core.String value) => $_setString(7, value);
  @$pb.TagNumber(8)
  $core.bool hasModel() => $_has(7);
  @$pb.TagNumber(8)
  void clearModel() => $_clearField(8);

  @$pb.TagNumber(9)
  $core.String get path => $_getSZ(8);
  @$pb.TagNumber(9)
  set path($core.String value) => $_setString(8, value);
  @$pb.TagNumber(9)
  $core.bool hasPath() => $_has(8);
  @$pb.TagNumber(9)
  void clearPath() => $_clearField(9);

  @$pb.TagNumber(10)
  $core.String get uuid => $_getSZ(9);
  @$pb.TagNumber(10)
  set uuid($core.String value) => $_setString(9, value);
  @$pb.TagNumber(10)
  $core.bool hasUuid() => $_has(9);
  @$pb.TagNumber(10)
  void clearUuid() => $_clearField(10);

  @$pb.TagNumber(11)
  $core.String get role => $_getSZ(10);
  @$pb.TagNumber(11)
  set role($core.String value) => $_setString(10, value);
  @$pb.TagNumber(11)
  $core.bool hasRole() => $_has(10);
  @$pb.TagNumber(11)
  void clearRole() => $_clearField(11);

  @$pb.TagNumber(12)
  $core.String get time => $_getSZ(11);
  @$pb.TagNumber(12)
  set time($core.String value) => $_setString(11, value);
  @$pb.TagNumber(12)
  $core.bool hasTime() => $_has(11);
  @$pb.TagNumber(12)
  void clearTime() => $_clearField(12);

  @$pb.TagNumber(13)
  $core.String get snippet => $_getSZ(12);
  @$pb.TagNumber(13)
  set snippet($core.String value) => $_setString(12, value);
  @$pb.TagNumber(13)
  $core.bool hasSnippet() => $_has(12);
  @$pb.TagNumber(13)
  void clearSnippet() => $_clearField(13);

  @$pb.TagNumber(14)
  $pb.PbList<MatchSpan> get matches => $_getList(13);
}

class SearchResponse extends $pb.GeneratedMessage {
  factory SearchResponse({
    $core.Iterable<SearchHit>? hits,
    $core.int? scanned,
    $core.int? indexed,
    $core.bool? truncated,
  }) {
    final result = SearchResponse._();
    if (hits != null) result.hits.addAll(hits);
    if (scanned != null) result.scanned = scanned;
    if (indexed != null) result.indexed = indexed;
    if (truncated != null) result.truncated = truncated;
    return result;
  }

  SearchResponse._();

  factory SearchResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SearchResponse()..mergeFromBuffer(data, registry);
  factory SearchResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      SearchResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'SearchResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: SearchResponse.$_createMessage)
    ..pPM<SearchHit>(1, _omitFieldNames ? '' : 'hits',
        subBuilder: SearchHit.$_createMessage)
    ..aI(2, _omitFieldNames ? '' : 'scanned')
    ..aI(3, _omitFieldNames ? '' : 'indexed')
    ..aOB(4, _omitFieldNames ? '' : 'truncated')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SearchResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  SearchResponse copyWith(void Function(SearchResponse) updates) =>
      super.copyWith((message) => updates(message as SearchResponse))
          as SearchResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use SearchResponse() / SearchResponse.new instead')
  static SearchResponse create() => SearchResponse._();
  static $pb.GeneratedMessage $_createMessage() => SearchResponse._();
  @$core.override
  SearchResponse createEmptyInstance() => SearchResponse._();
  @$core.pragma('dart2js:noInline')
  static SearchResponse getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<SearchResponse>(
          SearchResponse.$_createMessage);
  static SearchResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<SearchHit> get hits => $_getList(0);

  @$pb.TagNumber(2)
  $core.int get scanned => $_getIZ(1);
  @$pb.TagNumber(2)
  set scanned($core.int value) => $_setSignedInt32(1, value);
  @$pb.TagNumber(2)
  $core.bool hasScanned() => $_has(1);
  @$pb.TagNumber(2)
  void clearScanned() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.int get indexed => $_getIZ(2);
  @$pb.TagNumber(3)
  set indexed($core.int value) => $_setSignedInt32(2, value);
  @$pb.TagNumber(3)
  $core.bool hasIndexed() => $_has(2);
  @$pb.TagNumber(3)
  void clearIndexed() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.bool get truncated => $_getBF(3);
  @$pb.TagNumber(4)
  set truncated($core.bool value) => $_setBool(3, value);
  @$pb.TagNumber(4)
  $core.bool hasTruncated() => $_has(3);
  @$pb.TagNumber(4)
  void clearTruncated() => $_clearField(4);
}

class ListPromptsRequest extends $pb.GeneratedMessage {
  factory ListPromptsRequest({
    $core.String? ws,
    $core.String? tab,
  }) {
    final result = ListPromptsRequest._();
    if (ws != null) result.ws = ws;
    if (tab != null) result.tab = tab;
    return result;
  }

  ListPromptsRequest._();

  factory ListPromptsRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ListPromptsRequest()..mergeFromBuffer(data, registry);
  factory ListPromptsRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ListPromptsRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ListPromptsRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: ListPromptsRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'tab')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ListPromptsRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ListPromptsRequest copyWith(void Function(ListPromptsRequest) updates) =>
      super.copyWith((message) => updates(message as ListPromptsRequest))
          as ListPromptsRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use ListPromptsRequest() / ListPromptsRequest.new instead')
  static ListPromptsRequest create() => ListPromptsRequest._();
  static $pb.GeneratedMessage $_createMessage() => ListPromptsRequest._();
  @$core.override
  ListPromptsRequest createEmptyInstance() => ListPromptsRequest._();
  @$core.pragma('dart2js:noInline')
  static ListPromptsRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ListPromptsRequest>(
          ListPromptsRequest.$_createMessage);
  static ListPromptsRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get tab => $_getSZ(1);
  @$pb.TagNumber(2)
  set tab($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTab() => $_has(1);
  @$pb.TagNumber(2)
  void clearTab() => $_clearField(2);
}

class ListPromptsResponse extends $pb.GeneratedMessage {
  factory ListPromptsResponse({
    $core.Iterable<$core.String>? prompts,
  }) {
    final result = ListPromptsResponse._();
    if (prompts != null) result.prompts.addAll(prompts);
    return result;
  }

  ListPromptsResponse._();

  factory ListPromptsResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ListPromptsResponse()..mergeFromBuffer(data, registry);
  factory ListPromptsResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      ListPromptsResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'ListPromptsResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: ListPromptsResponse.$_createMessage)
    ..pPS(1, _omitFieldNames ? '' : 'prompts')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ListPromptsResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  ListPromptsResponse copyWith(void Function(ListPromptsResponse) updates) =>
      super.copyWith((message) => updates(message as ListPromptsResponse))
          as ListPromptsResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core
      .Deprecated('Use ListPromptsResponse() / ListPromptsResponse.new instead')
  static ListPromptsResponse create() => ListPromptsResponse._();
  static $pb.GeneratedMessage $_createMessage() => ListPromptsResponse._();
  @$core.override
  ListPromptsResponse createEmptyInstance() => ListPromptsResponse._();
  @$core.pragma('dart2js:noInline')
  static ListPromptsResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<ListPromptsResponse>(
          ListPromptsResponse.$_createMessage);
  static ListPromptsResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<$core.String> get prompts => $_getList(0);
}

class OutboxItem extends $pb.GeneratedMessage {
  factory OutboxItem({
    $core.String? id,
    $core.String? ws,
    $core.String? tab,
    $core.String? text,
    $core.String? deviceLabel,
    $fixnum.Int64? createdAtMs,
    $fixnum.Int64? updatedAtMs,
    $core.List<$core.int>? attachmentsJson,
  }) {
    final result = OutboxItem._();
    if (id != null) result.id = id;
    if (ws != null) result.ws = ws;
    if (tab != null) result.tab = tab;
    if (text != null) result.text = text;
    if (deviceLabel != null) result.deviceLabel = deviceLabel;
    if (createdAtMs != null) result.createdAtMs = createdAtMs;
    if (updatedAtMs != null) result.updatedAtMs = updatedAtMs;
    if (attachmentsJson != null) result.attachmentsJson = attachmentsJson;
    return result;
  }

  OutboxItem._();

  factory OutboxItem.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxItem()..mergeFromBuffer(data, registry);
  factory OutboxItem.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxItem()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OutboxItem',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: OutboxItem.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'id')
    ..aOS(2, _omitFieldNames ? '' : 'ws')
    ..aOS(3, _omitFieldNames ? '' : 'tab')
    ..aOS(4, _omitFieldNames ? '' : 'text')
    ..aOS(5, _omitFieldNames ? '' : 'deviceLabel')
    ..aInt64(6, _omitFieldNames ? '' : 'createdAtMs')
    ..aInt64(7, _omitFieldNames ? '' : 'updatedAtMs')
    ..a<$core.List<$core.int>>(
        8, _omitFieldNames ? '' : 'attachmentsJson', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxItem clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxItem copyWith(void Function(OutboxItem) updates) =>
      super.copyWith((message) => updates(message as OutboxItem)) as OutboxItem;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use OutboxItem() / OutboxItem.new instead')
  static OutboxItem create() => OutboxItem._();
  static $pb.GeneratedMessage $_createMessage() => OutboxItem._();
  @$core.override
  OutboxItem createEmptyInstance() => OutboxItem._();
  @$core.pragma('dart2js:noInline')
  static OutboxItem getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<OutboxItem>(OutboxItem.$_createMessage);
  static OutboxItem? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get id => $_getSZ(0);
  @$pb.TagNumber(1)
  set id($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasId() => $_has(0);
  @$pb.TagNumber(1)
  void clearId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get ws => $_getSZ(1);
  @$pb.TagNumber(2)
  set ws($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasWs() => $_has(1);
  @$pb.TagNumber(2)
  void clearWs() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get tab => $_getSZ(2);
  @$pb.TagNumber(3)
  set tab($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasTab() => $_has(2);
  @$pb.TagNumber(3)
  void clearTab() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get text => $_getSZ(3);
  @$pb.TagNumber(4)
  set text($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasText() => $_has(3);
  @$pb.TagNumber(4)
  void clearText() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.String get deviceLabel => $_getSZ(4);
  @$pb.TagNumber(5)
  set deviceLabel($core.String value) => $_setString(4, value);
  @$pb.TagNumber(5)
  $core.bool hasDeviceLabel() => $_has(4);
  @$pb.TagNumber(5)
  void clearDeviceLabel() => $_clearField(5);

  @$pb.TagNumber(6)
  $fixnum.Int64 get createdAtMs => $_getI64(5);
  @$pb.TagNumber(6)
  set createdAtMs($fixnum.Int64 value) => $_setInt64(5, value);
  @$pb.TagNumber(6)
  $core.bool hasCreatedAtMs() => $_has(5);
  @$pb.TagNumber(6)
  void clearCreatedAtMs() => $_clearField(6);

  @$pb.TagNumber(7)
  $fixnum.Int64 get updatedAtMs => $_getI64(6);
  @$pb.TagNumber(7)
  set updatedAtMs($fixnum.Int64 value) => $_setInt64(6, value);
  @$pb.TagNumber(7)
  $core.bool hasUpdatedAtMs() => $_has(6);
  @$pb.TagNumber(7)
  void clearUpdatedAtMs() => $_clearField(7);

  @$pb.TagNumber(8)
  $core.List<$core.int> get attachmentsJson => $_getN(7);
  @$pb.TagNumber(8)
  set attachmentsJson($core.List<$core.int> value) => $_setBytes(7, value);
  @$pb.TagNumber(8)
  $core.bool hasAttachmentsJson() => $_has(7);
  @$pb.TagNumber(8)
  void clearAttachmentsJson() => $_clearField(8);
}

class OutboxListRequest extends $pb.GeneratedMessage {
  factory OutboxListRequest({
    $core.String? ws,
    $core.String? tab,
  }) {
    final result = OutboxListRequest._();
    if (ws != null) result.ws = ws;
    if (tab != null) result.tab = tab;
    return result;
  }

  OutboxListRequest._();

  factory OutboxListRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxListRequest()..mergeFromBuffer(data, registry);
  factory OutboxListRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxListRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OutboxListRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: OutboxListRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'tab')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxListRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxListRequest copyWith(void Function(OutboxListRequest) updates) =>
      super.copyWith((message) => updates(message as OutboxListRequest))
          as OutboxListRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use OutboxListRequest() / OutboxListRequest.new instead')
  static OutboxListRequest create() => OutboxListRequest._();
  static $pb.GeneratedMessage $_createMessage() => OutboxListRequest._();
  @$core.override
  OutboxListRequest createEmptyInstance() => OutboxListRequest._();
  @$core.pragma('dart2js:noInline')
  static OutboxListRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<OutboxListRequest>(
          OutboxListRequest.$_createMessage);
  static OutboxListRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get tab => $_getSZ(1);
  @$pb.TagNumber(2)
  set tab($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTab() => $_has(1);
  @$pb.TagNumber(2)
  void clearTab() => $_clearField(2);
}

class OutboxListResponse extends $pb.GeneratedMessage {
  factory OutboxListResponse({
    $core.Iterable<OutboxItem>? items,
  }) {
    final result = OutboxListResponse._();
    if (items != null) result.items.addAll(items);
    return result;
  }

  OutboxListResponse._();

  factory OutboxListResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxListResponse()..mergeFromBuffer(data, registry);
  factory OutboxListResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxListResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OutboxListResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: OutboxListResponse.$_createMessage)
    ..pPM<OutboxItem>(1, _omitFieldNames ? '' : 'items',
        subBuilder: OutboxItem.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxListResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxListResponse copyWith(void Function(OutboxListResponse) updates) =>
      super.copyWith((message) => updates(message as OutboxListResponse))
          as OutboxListResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use OutboxListResponse() / OutboxListResponse.new instead')
  static OutboxListResponse create() => OutboxListResponse._();
  static $pb.GeneratedMessage $_createMessage() => OutboxListResponse._();
  @$core.override
  OutboxListResponse createEmptyInstance() => OutboxListResponse._();
  @$core.pragma('dart2js:noInline')
  static OutboxListResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<OutboxListResponse>(
          OutboxListResponse.$_createMessage);
  static OutboxListResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $pb.PbList<OutboxItem> get items => $_getList(0);
}

class OutboxAddRequest extends $pb.GeneratedMessage {
  factory OutboxAddRequest({
    $core.String? ws,
    $core.String? tab,
    $core.String? text,
    $core.String? deviceLabel,
    $core.List<$core.int>? attachmentsJson,
  }) {
    final result = OutboxAddRequest._();
    if (ws != null) result.ws = ws;
    if (tab != null) result.tab = tab;
    if (text != null) result.text = text;
    if (deviceLabel != null) result.deviceLabel = deviceLabel;
    if (attachmentsJson != null) result.attachmentsJson = attachmentsJson;
    return result;
  }

  OutboxAddRequest._();

  factory OutboxAddRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxAddRequest()..mergeFromBuffer(data, registry);
  factory OutboxAddRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxAddRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OutboxAddRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: OutboxAddRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'tab')
    ..aOS(3, _omitFieldNames ? '' : 'text')
    ..aOS(4, _omitFieldNames ? '' : 'deviceLabel')
    ..a<$core.List<$core.int>>(
        5, _omitFieldNames ? '' : 'attachmentsJson', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxAddRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxAddRequest copyWith(void Function(OutboxAddRequest) updates) =>
      super.copyWith((message) => updates(message as OutboxAddRequest))
          as OutboxAddRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use OutboxAddRequest() / OutboxAddRequest.new instead')
  static OutboxAddRequest create() => OutboxAddRequest._();
  static $pb.GeneratedMessage $_createMessage() => OutboxAddRequest._();
  @$core.override
  OutboxAddRequest createEmptyInstance() => OutboxAddRequest._();
  @$core.pragma('dart2js:noInline')
  static OutboxAddRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<OutboxAddRequest>(
          OutboxAddRequest.$_createMessage);
  static OutboxAddRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get tab => $_getSZ(1);
  @$pb.TagNumber(2)
  set tab($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTab() => $_has(1);
  @$pb.TagNumber(2)
  void clearTab() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get text => $_getSZ(2);
  @$pb.TagNumber(3)
  set text($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasText() => $_has(2);
  @$pb.TagNumber(3)
  void clearText() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get deviceLabel => $_getSZ(3);
  @$pb.TagNumber(4)
  set deviceLabel($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasDeviceLabel() => $_has(3);
  @$pb.TagNumber(4)
  void clearDeviceLabel() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.List<$core.int> get attachmentsJson => $_getN(4);
  @$pb.TagNumber(5)
  set attachmentsJson($core.List<$core.int> value) => $_setBytes(4, value);
  @$pb.TagNumber(5)
  $core.bool hasAttachmentsJson() => $_has(4);
  @$pb.TagNumber(5)
  void clearAttachmentsJson() => $_clearField(5);
}

class OutboxAddResponse extends $pb.GeneratedMessage {
  factory OutboxAddResponse({
    OutboxItem? item,
  }) {
    final result = OutboxAddResponse._();
    if (item != null) result.item = item;
    return result;
  }

  OutboxAddResponse._();

  factory OutboxAddResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxAddResponse()..mergeFromBuffer(data, registry);
  factory OutboxAddResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxAddResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OutboxAddResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: OutboxAddResponse.$_createMessage)
    ..aOM<OutboxItem>(1, _omitFieldNames ? '' : 'item',
        subBuilder: OutboxItem.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxAddResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxAddResponse copyWith(void Function(OutboxAddResponse) updates) =>
      super.copyWith((message) => updates(message as OutboxAddResponse))
          as OutboxAddResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use OutboxAddResponse() / OutboxAddResponse.new instead')
  static OutboxAddResponse create() => OutboxAddResponse._();
  static $pb.GeneratedMessage $_createMessage() => OutboxAddResponse._();
  @$core.override
  OutboxAddResponse createEmptyInstance() => OutboxAddResponse._();
  @$core.pragma('dart2js:noInline')
  static OutboxAddResponse getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<OutboxAddResponse>(
          OutboxAddResponse.$_createMessage);
  static OutboxAddResponse? _defaultInstance;

  @$pb.TagNumber(1)
  OutboxItem get item => $_getN(0);
  @$pb.TagNumber(1)
  set item(OutboxItem value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasItem() => $_has(0);
  @$pb.TagNumber(1)
  void clearItem() => $_clearField(1);
  @$pb.TagNumber(1)
  OutboxItem ensureItem() => $_ensure(0);
}

class OutboxEditRequest extends $pb.GeneratedMessage {
  factory OutboxEditRequest({
    $core.String? ws,
    $core.String? tab,
    $core.String? id,
    $core.String? text,
    $core.List<$core.int>? attachmentsJson,
  }) {
    final result = OutboxEditRequest._();
    if (ws != null) result.ws = ws;
    if (tab != null) result.tab = tab;
    if (id != null) result.id = id;
    if (text != null) result.text = text;
    if (attachmentsJson != null) result.attachmentsJson = attachmentsJson;
    return result;
  }

  OutboxEditRequest._();

  factory OutboxEditRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxEditRequest()..mergeFromBuffer(data, registry);
  factory OutboxEditRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxEditRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OutboxEditRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: OutboxEditRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'tab')
    ..aOS(3, _omitFieldNames ? '' : 'id')
    ..aOS(4, _omitFieldNames ? '' : 'text')
    ..a<$core.List<$core.int>>(
        5, _omitFieldNames ? '' : 'attachmentsJson', $pb.PbFieldType.OY)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxEditRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxEditRequest copyWith(void Function(OutboxEditRequest) updates) =>
      super.copyWith((message) => updates(message as OutboxEditRequest))
          as OutboxEditRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use OutboxEditRequest() / OutboxEditRequest.new instead')
  static OutboxEditRequest create() => OutboxEditRequest._();
  static $pb.GeneratedMessage $_createMessage() => OutboxEditRequest._();
  @$core.override
  OutboxEditRequest createEmptyInstance() => OutboxEditRequest._();
  @$core.pragma('dart2js:noInline')
  static OutboxEditRequest getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<OutboxEditRequest>(
          OutboxEditRequest.$_createMessage);
  static OutboxEditRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get tab => $_getSZ(1);
  @$pb.TagNumber(2)
  set tab($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTab() => $_has(1);
  @$pb.TagNumber(2)
  void clearTab() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get id => $_getSZ(2);
  @$pb.TagNumber(3)
  set id($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasId() => $_has(2);
  @$pb.TagNumber(3)
  void clearId() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.String get text => $_getSZ(3);
  @$pb.TagNumber(4)
  set text($core.String value) => $_setString(3, value);
  @$pb.TagNumber(4)
  $core.bool hasText() => $_has(3);
  @$pb.TagNumber(4)
  void clearText() => $_clearField(4);

  @$pb.TagNumber(5)
  $core.List<$core.int> get attachmentsJson => $_getN(4);
  @$pb.TagNumber(5)
  set attachmentsJson($core.List<$core.int> value) => $_setBytes(4, value);
  @$pb.TagNumber(5)
  $core.bool hasAttachmentsJson() => $_has(4);
  @$pb.TagNumber(5)
  void clearAttachmentsJson() => $_clearField(5);
}

class OutboxEditResponse extends $pb.GeneratedMessage {
  factory OutboxEditResponse({
    OutboxItem? item,
  }) {
    final result = OutboxEditResponse._();
    if (item != null) result.item = item;
    return result;
  }

  OutboxEditResponse._();

  factory OutboxEditResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxEditResponse()..mergeFromBuffer(data, registry);
  factory OutboxEditResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxEditResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OutboxEditResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: OutboxEditResponse.$_createMessage)
    ..aOM<OutboxItem>(1, _omitFieldNames ? '' : 'item',
        subBuilder: OutboxItem.$_createMessage)
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxEditResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxEditResponse copyWith(void Function(OutboxEditResponse) updates) =>
      super.copyWith((message) => updates(message as OutboxEditResponse))
          as OutboxEditResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use OutboxEditResponse() / OutboxEditResponse.new instead')
  static OutboxEditResponse create() => OutboxEditResponse._();
  static $pb.GeneratedMessage $_createMessage() => OutboxEditResponse._();
  @$core.override
  OutboxEditResponse createEmptyInstance() => OutboxEditResponse._();
  @$core.pragma('dart2js:noInline')
  static OutboxEditResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<OutboxEditResponse>(
          OutboxEditResponse.$_createMessage);
  static OutboxEditResponse? _defaultInstance;

  @$pb.TagNumber(1)
  OutboxItem get item => $_getN(0);
  @$pb.TagNumber(1)
  set item(OutboxItem value) => $_setField(1, value);
  @$pb.TagNumber(1)
  $core.bool hasItem() => $_has(0);
  @$pb.TagNumber(1)
  void clearItem() => $_clearField(1);
  @$pb.TagNumber(1)
  OutboxItem ensureItem() => $_ensure(0);
}

class OutboxRemoveRequest extends $pb.GeneratedMessage {
  factory OutboxRemoveRequest({
    $core.String? ws,
    $core.String? tab,
    $core.String? id,
  }) {
    final result = OutboxRemoveRequest._();
    if (ws != null) result.ws = ws;
    if (tab != null) result.tab = tab;
    if (id != null) result.id = id;
    return result;
  }

  OutboxRemoveRequest._();

  factory OutboxRemoveRequest.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxRemoveRequest()..mergeFromBuffer(data, registry);
  factory OutboxRemoveRequest.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxRemoveRequest()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OutboxRemoveRequest',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: OutboxRemoveRequest.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'ws')
    ..aOS(2, _omitFieldNames ? '' : 'tab')
    ..aOS(3, _omitFieldNames ? '' : 'id')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxRemoveRequest clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxRemoveRequest copyWith(void Function(OutboxRemoveRequest) updates) =>
      super.copyWith((message) => updates(message as OutboxRemoveRequest))
          as OutboxRemoveRequest;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core
      .Deprecated('Use OutboxRemoveRequest() / OutboxRemoveRequest.new instead')
  static OutboxRemoveRequest create() => OutboxRemoveRequest._();
  static $pb.GeneratedMessage $_createMessage() => OutboxRemoveRequest._();
  @$core.override
  OutboxRemoveRequest createEmptyInstance() => OutboxRemoveRequest._();
  @$core.pragma('dart2js:noInline')
  static OutboxRemoveRequest getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<OutboxRemoveRequest>(
          OutboxRemoveRequest.$_createMessage);
  static OutboxRemoveRequest? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get ws => $_getSZ(0);
  @$pb.TagNumber(1)
  set ws($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasWs() => $_has(0);
  @$pb.TagNumber(1)
  void clearWs() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get tab => $_getSZ(1);
  @$pb.TagNumber(2)
  set tab($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasTab() => $_has(1);
  @$pb.TagNumber(2)
  void clearTab() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get id => $_getSZ(2);
  @$pb.TagNumber(3)
  set id($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasId() => $_has(2);
  @$pb.TagNumber(3)
  void clearId() => $_clearField(3);
}

class OutboxRemoveResponse extends $pb.GeneratedMessage {
  factory OutboxRemoveResponse({
    $core.bool? removed,
  }) {
    final result = OutboxRemoveResponse._();
    if (removed != null) result.removed = removed;
    return result;
  }

  OutboxRemoveResponse._();

  factory OutboxRemoveResponse.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxRemoveResponse()..mergeFromBuffer(data, registry);
  factory OutboxRemoveResponse.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      OutboxRemoveResponse()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'OutboxRemoveResponse',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: OutboxRemoveResponse.$_createMessage)
    ..aOB(1, _omitFieldNames ? '' : 'removed')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxRemoveResponse clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  OutboxRemoveResponse copyWith(void Function(OutboxRemoveResponse) updates) =>
      super.copyWith((message) => updates(message as OutboxRemoveResponse))
          as OutboxRemoveResponse;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated(
      'Use OutboxRemoveResponse() / OutboxRemoveResponse.new instead')
  static OutboxRemoveResponse create() => OutboxRemoveResponse._();
  static $pb.GeneratedMessage $_createMessage() => OutboxRemoveResponse._();
  @$core.override
  OutboxRemoveResponse createEmptyInstance() => OutboxRemoveResponse._();
  @$core.pragma('dart2js:noInline')
  static OutboxRemoveResponse getDefault() => _defaultInstance ??=
      $pb.GeneratedMessage.$_defaultFor<OutboxRemoveResponse>(
          OutboxRemoveResponse.$_createMessage);
  static OutboxRemoveResponse? _defaultInstance;

  @$pb.TagNumber(1)
  $core.bool get removed => $_getBF(0);
  @$pb.TagNumber(1)
  set removed($core.bool value) => $_setBool(0, value);
  @$pb.TagNumber(1)
  $core.bool hasRemoved() => $_has(0);
  @$pb.TagNumber(1)
  void clearRemoved() => $_clearField(1);
}

class DbBridgeFrame extends $pb.GeneratedMessage {
  factory DbBridgeFrame({
    $core.String? id,
    $core.String? type,
    $core.String? device,
    $core.List<$core.int>? jsonPayload,
    $fixnum.Int64? timestampMs,
  }) {
    final result = DbBridgeFrame._();
    if (id != null) result.id = id;
    if (type != null) result.type = type;
    if (device != null) result.device = device;
    if (jsonPayload != null) result.jsonPayload = jsonPayload;
    if (timestampMs != null) result.timestampMs = timestampMs;
    return result;
  }

  DbBridgeFrame._();

  factory DbBridgeFrame.fromBuffer($core.List<$core.int> data,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      DbBridgeFrame()..mergeFromBuffer(data, registry);
  factory DbBridgeFrame.fromJson($core.String json,
          [$pb.ExtensionRegistry registry = $pb.ExtensionRegistry.EMPTY]) =>
      DbBridgeFrame()..mergeFromJson(json, registry);

  static final $pb.BuilderInfo _i = $pb.BuilderInfo(
      _omitMessageNames ? '' : 'DbBridgeFrame',
      package: const $pb.PackageName(_omitMessageNames ? '' : 'wren.agent.v1'),
      createEmptyInstance: DbBridgeFrame.$_createMessage)
    ..aOS(1, _omitFieldNames ? '' : 'id')
    ..aOS(2, _omitFieldNames ? '' : 'type')
    ..aOS(3, _omitFieldNames ? '' : 'device')
    ..a<$core.List<$core.int>>(
        4, _omitFieldNames ? '' : 'jsonPayload', $pb.PbFieldType.OY)
    ..aInt64(5, _omitFieldNames ? '' : 'timestampMs')
    ..hasRequiredFields = false;

  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  DbBridgeFrame clone() => deepCopy();
  @$core.Deprecated('See https://github.com/google/protobuf.dart/issues/998.')
  DbBridgeFrame copyWith(void Function(DbBridgeFrame) updates) =>
      super.copyWith((message) => updates(message as DbBridgeFrame))
          as DbBridgeFrame;

  @$core.override
  $pb.BuilderInfo get info_ => _i;

  @$core.pragma('dart2js:noInline')
  @$core.Deprecated('Use DbBridgeFrame() / DbBridgeFrame.new instead')
  static DbBridgeFrame create() => DbBridgeFrame._();
  static $pb.GeneratedMessage $_createMessage() => DbBridgeFrame._();
  @$core.override
  DbBridgeFrame createEmptyInstance() => DbBridgeFrame._();
  @$core.pragma('dart2js:noInline')
  static DbBridgeFrame getDefault() =>
      _defaultInstance ??= $pb.GeneratedMessage.$_defaultFor<DbBridgeFrame>(
          DbBridgeFrame.$_createMessage);
  static DbBridgeFrame? _defaultInstance;

  @$pb.TagNumber(1)
  $core.String get id => $_getSZ(0);
  @$pb.TagNumber(1)
  set id($core.String value) => $_setString(0, value);
  @$pb.TagNumber(1)
  $core.bool hasId() => $_has(0);
  @$pb.TagNumber(1)
  void clearId() => $_clearField(1);

  @$pb.TagNumber(2)
  $core.String get type => $_getSZ(1);
  @$pb.TagNumber(2)
  set type($core.String value) => $_setString(1, value);
  @$pb.TagNumber(2)
  $core.bool hasType() => $_has(1);
  @$pb.TagNumber(2)
  void clearType() => $_clearField(2);

  @$pb.TagNumber(3)
  $core.String get device => $_getSZ(2);
  @$pb.TagNumber(3)
  set device($core.String value) => $_setString(2, value);
  @$pb.TagNumber(3)
  $core.bool hasDevice() => $_has(2);
  @$pb.TagNumber(3)
  void clearDevice() => $_clearField(3);

  @$pb.TagNumber(4)
  $core.List<$core.int> get jsonPayload => $_getN(3);
  @$pb.TagNumber(4)
  set jsonPayload($core.List<$core.int> value) => $_setBytes(3, value);
  @$pb.TagNumber(4)
  $core.bool hasJsonPayload() => $_has(3);
  @$pb.TagNumber(4)
  void clearJsonPayload() => $_clearField(4);

  @$pb.TagNumber(5)
  $fixnum.Int64 get timestampMs => $_getI64(4);
  @$pb.TagNumber(5)
  set timestampMs($fixnum.Int64 value) => $_setInt64(4, value);
  @$pb.TagNumber(5)
  $core.bool hasTimestampMs() => $_has(4);
  @$pb.TagNumber(5)
  void clearTimestampMs() => $_clearField(5);
}

const $core.bool _omitFieldNames =
    $core.bool.fromEnvironment('protobuf.omit_field_names');
const $core.bool _omitMessageNames =
    $core.bool.fromEnvironment('protobuf.omit_message_names');
