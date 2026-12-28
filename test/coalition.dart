/// What macOS holds about a process, for the launchd tests (#1042, #1048).
library;

import 'dart:ffi';

import 'package:sshbox/src/session/local_process.dart';

/// The resource and jetsam coalitions of process [pid], as macOS has them.
(int, int) coalitions(int pid) => macCoalitions(pid)!;

/// The process macOS holds answerable for [pid].
int responsible(int pid) => DynamicLibrary.process()
    .lookupFunction<Int32 Function(Int32), int Function(int)>(
      'responsibility_get_pid_responsible_for_pid',
    )(pid);
