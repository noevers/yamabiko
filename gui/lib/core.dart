// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// Starting the core from the panel. The panel and yamabiko itself are two
// programs: yamabiko owns the adapter and the routes and needs administrator
// rights for them, the panel only talks to it. When the two are installed side
// by side the panel can start yamabiko, asking the system for those rights
// where its configuration needs them.

import 'dart:io';

/// Where yamabiko and its configuration are, if the panel can find them.
class CoreLauncher {
  final String core;
  final String config;
  const CoreLauncher(this.core, this.config);

  /// Looks beside the panel's own executable for `yamabiko` (`yamabiko.exe` on
  /// Windows) and `yamabiko.toml`; `YAMABIKO_CORE` and `YAMABIKO_CONFIG` name
  /// them outright. Null when either is missing.
  static CoreLauncher? find({
    Map<String, String>? environment,
    String? panelExecutable,
    bool? windows,
    bool Function(String path)? exists,
  }) {
    final env = environment ?? Platform.environment;
    final onWindows = windows ?? Platform.isWindows;
    final there = exists ?? (String p) => File(p).existsSync();
    final sep = onWindows ? r'\' : '/';
    final exe = panelExecutable ?? Platform.resolvedExecutable;
    final cut = exe.lastIndexOf(sep);
    final dir = cut < 0 ? '.' : exe.substring(0, cut);
    final core = env['YAMABIKO_CORE'] ??
        '$dir$sep${onWindows ? 'yamabiko.exe' : 'yamabiko'}';
    final config = env['YAMABIKO_CONFIG'] ?? '$dir${sep}yamabiko.toml';
    if (!there(core) || !there(config)) return null;
    return CoreLauncher(core, config);
  }

  /// Whether a configuration makes yamabiko create a network adapter, which is
  /// what needs administrator rights. One that only listens as a local proxy
  /// (`socks-listen`) does not.
  static bool needsRights(String toml) {
    for (final raw in toml.split('\n')) {
      final line = raw.trim();
      if (line.startsWith('[')) break; // the key is a top-level one
      final m =
          RegExp(r'''^socks-listen\s*=\s*["']([^"']*)["']''').firstMatch(line);
      if (m != null && m.group(1)!.trim().isNotEmpty) return false;
    }
    return true;
  }

  /// The command that starts yamabiko: directly, or through the system's
  /// prompt for administrator rights.
  (String executable, List<String> arguments) command(
      {required bool windows, required bool withRights}) {
    if (!withRights) return (core, ['-config', config]);
    if (!windows) return ('pkexec', [core, '-config', config]);
    String q(String s) => "'${s.replaceAll("'", "''")}'";
    return (
      'powershell.exe',
      [
        '-NoProfile',
        '-NonInteractive',
        '-WindowStyle',
        'Hidden',
        '-Command',
        // Start-Process joins its arguments with spaces and quotes none of them,
        // so a path with a space in it carries its own double quotes. The core
        // stays detached, but PowerShell returns errors to the panel.
        'try { Start-Process -FilePath ${q(core)} -ArgumentList ${q('-config')},${q('"$config"')} '
            '-Verb RunAs -WindowStyle Hidden -ErrorAction Stop; exit 0 } '
            'catch { [Console]::Error.WriteLine(\$_.Exception.Message); exit 1 }',
      ]
    );
  }

  /// Starts yamabiko and returns at once; whether it came up shows in the
  /// panel's next poll. Throws if the command could not be run at all.
  Future<void> start() async {
    final withRights = needsRights(await File(config).readAsString());
    final (exe, args) =
        command(windows: Platform.isWindows, withRights: withRights);
    if (Platform.isWindows && withRights) {
      // Start-Process launches the elevated core separately and returns, so
      // waiting for PowerShell here does not wait for the tunnel to stop. It
      // does let the GUI show an actual UAC/launch error instead of a vague
      // connection-refused message after a hidden failure.
      final result = await Process.run(exe, args);
      if (result.exitCode != 0) {
        final detail = [result.stderr, result.stdout]
            .map((s) => s.toString().trim())
            .where((s) => s.isNotEmpty)
            .join('\n');
        throw ProcessException(
          exe,
          args,
          detail.isEmpty
              ? 'the elevated launcher exited with code ${result.exitCode}'
              : detail,
          result.exitCode,
        );
      }
      return;
    }
    await Process.start(exe, args, mode: ProcessStartMode.detached);
  }
}
