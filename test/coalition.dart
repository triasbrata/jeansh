/// What macOS holds about a process, for the launchd tests (#1042, #1048).
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

/// The resource and jetsam coalitions of process [pid], as macOS has them.
(int, int) coalitions(int pid) {
  final procPidInfo = DynamicLibrary.process()
      .lookupFunction<
        Int32 Function(Int32, Int32, Uint64, Pointer<Uint64>, Int32),
        int Function(int, int, int, Pointer<Uint64>, int)
      >('proc_pidinfo');
  // PROC_PIDCOALITIONINFO: the two ids, then three words kept back.
  const flavor = 20, words = 5;
  final info = calloc<Uint64>(words);
  try {
    expect(procPidInfo(pid, flavor, 0, info, words * 8), words * 8);
    return (info[0], info[1]);
  } finally {
    calloc.free(info);
  }
}

/// The process macOS holds answerable for [pid].
int responsible(int pid) => DynamicLibrary.process()
    .lookupFunction<Int32 Function(Int32), int Function(int)>(
      'responsibility_get_pid_responsible_for_pid',
    )(pid);
