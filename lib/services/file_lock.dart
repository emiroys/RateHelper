import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../log.dart';

/// Mutual exclusion between the Home and overlay isolates for a shared file.
///
/// Both isolates run in the same Android process, so `RandomAccessFile.lock`
/// does not help: POSIX record locks belong to the process, and a second
/// isolate would be granted the lock the first one already holds. Instead the
/// lock is a sidecar file created with `O_EXCL`, which the kernel creates
/// atomically for exactly one caller.
///
/// A holder that dies mid-section (process kill) leaves the sidecar behind;
/// anything older than [staleAfter] is treated as abandoned and broken. The
/// guarded sections are tiny file writes, so a live holder never gets close.
///
/// If the lock cannot be taken within [timeout] the body still runs: a lost
/// increment is bad, but a tap that is never written at all is worse.
Future<T> withFileLock<T>(
  File target,
  Future<T> Function() body, {
  Duration timeout = const Duration(seconds: 2),
  Duration staleAfter = const Duration(seconds: 5),
}) async {
  final lock = File('${target.path}.lock');
  final acquired = await _acquire(lock, timeout, staleAfter);
  try {
    return await body();
  } finally {
    if (acquired) {
      try {
        await lock.delete();
      } catch (_) {}
    }
  }
}

Future<bool> _acquire(File lock, Duration timeout, Duration staleAfter) async {
  final watch = Stopwatch()..start();
  var delayMs = 2;
  try {
    await lock.parent.create(recursive: true);
  } catch (_) {}
  while (true) {
    try {
      await lock.create(exclusive: true);
      return true;
    } on FileSystemException {
      // Checked first: a create that fails for another reason (no space,
      // no permission) leaves no lock file, and "break the stale lock and
      // retry" would then spin forever without ever running the body.
      if (watch.elapsed >= timeout) {
        logd('file lock timed out: ${lock.path}', name: 'file_lock');
        return false;
      }
      // Always back off before the next attempt, even after breaking a stale
      // lock, so a create that keeps failing never busy-spins until timeout.
      await _breakIfStale(lock, staleAfter);
      await Future<void>.delayed(Duration(milliseconds: delayMs));
      delayMs = min(delayMs * 2, 25);
    }
  }
}

/// Deletes [lock] when its holder has evidently died (older than
/// [staleAfter]). A lock that vanished meanwhile was simply released.
Future<void> _breakIfStale(File lock, Duration staleAfter) async {
  try {
    final modified = await lock.lastModified();
    if (DateTime.now().difference(modified) <= staleAfter) return;
    await lock.delete();
  } catch (_) {}
}
