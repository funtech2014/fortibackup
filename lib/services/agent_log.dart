import 'package:flutter/foundation.dart';

/// Severity of an agent log line.
enum LogLevel {
  debug('DBG'),
  info('INF'),
  warn('WRN'),
  error('ERR');

  const LogLevel(this.tag);

  final String tag;
}

/// One structured entry in the agent's execution log.
class AgentLogEntry {
  AgentLogEntry({
    required this.level,
    required this.scope,
    required this.message,
    DateTime? at,
  }) : at = at ?? DateTime.now();

  final LogLevel level;

  /// Which subsystem emitted the line, e.g. `BlockSplitter`.
  final String scope;
  final String message;
  final DateTime at;

  String get clockTime {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(at.hour)}:${two(at.minute)}:${two(at.second)}';
  }

  @override
  String toString() => '$clockTime [${level.tag}] $scope: $message';
}

/// Terminal logger shared by the agent services.
///
/// Everything funnels through here so the console output stays uniform and the
/// tray UI can replay recent lines without each service keeping its own
/// buffer. Entries are held in a bounded ring so a long-running agent cannot
/// grow the buffer without limit.
class AgentLog {
  AgentLog._();

  static final AgentLog instance = AgentLog._();

  static const int maxEntries = 300;

  final List<AgentLogEntry> _entries = <AgentLogEntry>[];

  /// Lowest level that reaches the terminal. Debug lines are dropped in
  /// release builds to keep the shipped agent quiet.
  LogLevel minimumLevel = kDebugMode ? LogLevel.debug : LogLevel.info;

  /// Fan-out for the UI. Kept as a plain callback list rather than a stream so
  /// listeners cannot leak a subscription if the agent restarts.
  final List<void Function(AgentLogEntry)> _listeners =
      <void Function(AgentLogEntry)>[];

  List<AgentLogEntry> get entries => List<AgentLogEntry>.unmodifiable(_entries);

  /// Most recent lines first, capped at [limit].
  List<AgentLogEntry> recent({int limit = 50}) =>
      _entries.reversed.take(limit).toList(growable: false);

  void addListener(void Function(AgentLogEntry) listener) =>
      _listeners.add(listener);

  void removeListener(void Function(AgentLogEntry) listener) =>
      _listeners.remove(listener);

  void debug(String scope, String message) =>
      _write(LogLevel.debug, scope, message);

  void info(String scope, String message) =>
      _write(LogLevel.info, scope, message);

  void warn(String scope, String message) =>
      _write(LogLevel.warn, scope, message);

  void error(String scope, String message) =>
      _write(LogLevel.error, scope, message);

  void clear() => _entries.clear();

  void _write(LogLevel level, String scope, String message) {
    final AgentLogEntry entry = AgentLogEntry(
      level: level,
      scope: scope,
      message: message,
    );

    _entries.add(entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(0, _entries.length - maxEntries);
    }

    if (level.index >= minimumLevel.index) {
      debugPrint(entry.toString());
    }

    // A misbehaving listener must not take the backup run down with it.
    for (final void Function(AgentLogEntry) listener
        in List<void Function(AgentLogEntry)>.from(_listeners)) {
      try {
        listener(entry);
      } catch (e) {
        debugPrint('AgentLog: listener threw $e');
      }
    }
  }
}
