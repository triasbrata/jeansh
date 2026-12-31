/// What this process holds and has used, asked of the kernel through
/// `dart:ffi`, so the Mac runner has no code for it.
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Sizes in bytes. [footprint] is what macOS counts (`phys_footprint`,
/// Activity Monitor's Memory) and [peak] its highest since the start, which
/// also holds a spike that came and went between two readings.
///
/// [dartHeap] is the written memory nothing tagged. The Dart VM maps its heap
/// that way, so this is the heap and a little more: a release has no other way
/// to ask. Finding it walks every region, some milliseconds, so it is read only
/// when [readProcessUsage] is asked for `heap`. [cpu] is the processor time used
/// since the start.
///
/// Off macOS only the resident size is known.
typedef ProcessUsage = ({
  int footprint,
  int peak,
  int? dartHeap,
  Duration? cpu,
});

ProcessUsage readProcessUsage({bool heap = true}) => Platform.isMacOS
    ? _readMac(heap)
    : (
        footprint: ProcessInfo.currentRss,
        peak: ProcessInfo.maxRss,
        dartHeap: null,
        cpu: null,
      );

final _system = DynamicLibrary.process();

/// `proc_pid_rusage` and `getrusage` both fill a buffer the caller gives.
final _procPidRusage = _system
    .lookupFunction<
      Int32 Function(Int32, Int32, Pointer<Uint8>),
      int Function(int, int, Pointer<Uint8>)
    >('proc_pid_rusage');

final _getrusage = _system
    .lookupFunction<
      Int32 Function(Int32, Pointer<Uint8>),
      int Function(int, Pointer<Uint8>)
    >('getrusage');

final _regionRecurse = _system
    .lookupFunction<
      Int32 Function(
        Uint32,
        Pointer<Uint64>,
        Pointer<Uint64>,
        Pointer<Uint32>,
        Pointer<Uint8>,
        Pointer<Uint32>,
      ),
      int Function(
        int,
        Pointer<Uint64>,
        Pointer<Uint64>,
        Pointer<Uint32>,
        Pointer<Uint8>,
        Pointer<Uint32>,
      )
    >('mach_vm_region_recurse');

final _task = _system.lookup<Uint32>('mach_task_self_').value;

final _pageSize = _system.lookupFunction<Int32 Function(), int Function()>(
  'getpagesize',
)();

ProcessUsage _readMac(bool heap) => using((arena) {
  // `rusage_info_v4`: ri_phys_footprint at 72, ri_lifetime_max_phys_footprint
  // at 240, 296 bytes.
  final info = arena<Uint8>(296);
  final read = _procPidRusage(pid, 4, info) == 0;
  final bytes = ByteData.sublistView(info.asTypedList(296));
  // `rusage`: ru_utime at 0 and ru_stime at 16, each a long of seconds and an
  // int of microseconds.
  final used = arena<Uint8>(144);
  Duration? cpu;
  if (_getrusage(0, used) == 0) {
    final times = ByteData.sublistView(used.asTypedList(144));
    int micros(int at) =>
        times.getInt64(at, Endian.host) * Duration.microsecondsPerSecond +
        times.getInt32(at + 8, Endian.host);
    cpu = Duration(microseconds: micros(0) + micros(16));
  }
  return (
    footprint: read ? bytes.getUint64(72, Endian.host) : ProcessInfo.currentRss,
    peak: read ? bytes.getUint64(240, Endian.host) : ProcessInfo.maxRss,
    dartHeap: heap ? _untagged(arena) : null,
    cpu: cpu,
  );
});

/// Walks every region of the process and adds up the dirtied and swapped out
/// pages of those with no tag.
int _untagged(Arena arena) {
  // `vm_region_submap_info_64`, 21 ints: user_tag at 20, pages_swapped_out at
  // 32, pages_dirtied at 36, is_submap at 48.
  const size = 84;
  final address = arena<Uint64>();
  final length = arena<Uint64>();
  final depth = arena<Uint32>();
  final count = arena<Uint32>();
  final info = arena<Uint8>(size);
  final fields = ByteData.sublistView(info.asTypedList(size));
  address.value = 0;
  depth.value = 0;
  var pages = 0;
  // A bound, in case the kernel ever stops moving on.
  for (var regions = 0; regions < 100000; regions++) {
    count.value = size ~/ 4;
    if (_regionRecurse(_task, address, length, depth, info, count) != 0) break;
    // A submap is the system's shared libraries: stepped over, not into,
    // which would be thousands of regions more.
    if (fields.getInt32(48, Endian.host) == 0 &&
        fields.getUint32(20, Endian.host) == 0) {
      pages +=
          fields.getUint32(32, Endian.host) + fields.getUint32(36, Endian.host);
    }
    address.value += length.value;
  }
  return pages * _pageSize;
}
