// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// yamabiko — Flutter control panel for the tsubasa client (yamabiko-core).
//
// A thin UI over yamabiko-core's local HTTP control API:
//   GET  /status              -> { active, exits[], stats{...} }
//   POST /switch?exit=NAME      -> seamless exit switch, returns new status
//   GET  /config/fields        -> structured config JSON (for the form)
//   POST /config/fields (json)  -> compose + persist TOML (password preserved)
//   GET  /config               -> raw TOML  | POST /config (toml) -> save raw
//   GET/POST/DELETE /socks/keys -> the keys of devices | GET /socks/qr -> PNG
// The core owns the TUN + routing (runs elevated); this app only drives it.
// Override the core address with --dart-define=YAMABIKO_CONTROL=http://host:port.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'core.dart';
import 'devicespage.dart';
import 'l10n.dart';
import 'logs.dart';
import 'namespage.dart';
import 'rail.dart';
import 'theme.dart';
import 'windowbar.dart';

const String controlBase = String.fromEnvironment(
  'YAMABIKO_CONTROL',
  defaultValue: 'http://127.0.0.1:9301',
);

bool get _desktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;
bool _desktopReady = false;

/// The window's controls, once the system title bar has been taken off: the
/// panel's top bar is then the title bar. Null where the system keeps its own.
WindowControls? appWindow;
final ValueNotifier<bool> _windowMaximized = ValueNotifier<bool>(false);

WindowControls _realWindow() => WindowControls(
      minimize: () => windowManager.minimize().ignore(),
      toggleMaximize: () async {
        if (await windowManager.isMaximized()) {
          await windowManager.unmaximize();
        } else {
          await windowManager.maximize();
        }
      },
      close: () => windowManager.close().ignore(),
      startDrag: () => windowManager.startDragging().ignore(),
      maximized: _windowMaximized,
    );

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await loadLook();
  await loadLang();
  if (_desktop) {
    try {
      await windowManager.ensureInitialized();
      try {
        // No title bar of the system's: the bar across the top of the panel
        // moves the window and has its buttons. Windows and Linux; macOS
        // keeps its own, whose buttons sit on the other side.
        if (!Platform.isMacOS) {
          await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
          _windowMaximized.value = await windowManager.isMaximized();
          appWindow = _realWindow();
        }
      } catch (_) {/* the system's title bar stays */}
      try {
        launchAtStartup.setup(
            appName: 'yamabiko', appPath: Platform.resolvedExecutable);
      } catch (_) {/* startup integration is optional */}
      if (await _setupTray()) {
        await windowManager
            .setPreventClose(true); // close button -> hide to tray
        _desktopReady = true;
        // The tray's menu is the system's, outside the widget tree: it is
        // written again in the new language.
        lang.addListener(() => rebuildTrayMenu().ignore());
      }
    } catch (_) {
      /* run as a normal window if desktop integration is unavailable */
    }
  }
  runApp(const YamabikoApp());
}

// _setupTray installs the system-tray icon + menu (Show / Run at startup / Quit).
Future<bool> _setupTray() async {
  try {
    await trayManager.setIcon('assets/tray.ico');
    await trayManager.setToolTip('yamabiko');
    await rebuildTrayMenu();
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> rebuildTrayMenu() async {
  var startup = false;
  try {
    startup = await launchAtStartup.isEnabled();
  } catch (_) {}
  await trayManager.setContextMenu(Menu(items: [
    MenuItem(key: 'show', label: tr('Show')),
    MenuItem.separator(),
    MenuItem.checkbox(
        key: 'startup', label: tr('Run at startup'), checked: startup),
    MenuItem.separator(),
    MenuItem(key: 'quit', label: tr('Quit')),
  ]));
}

class YamabikoApp extends StatelessWidget {
  /// The page the app opens on; the panel itself unless a test supplies one
  /// that talks to a core of its own.
  final Widget? home;
  const YamabikoApp({super.key, this.home});
  @override
  Widget build(BuildContext context) {
    // A new line colour or night service comes through the theme; a new
    // language through LangScope, which rebuilds everything under it.
    return LangScope(
      child: ValueListenableBuilder<Look>(
        valueListenable: look,
        builder: (context, l, _) => MaterialApp(
          title: 'yamabiko',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(l),
          home: home ?? HomeShell(window: appWindow),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// API client
// ---------------------------------------------------------------------------

class Api {
  final String base;
  final http.Client _client;
  Api(this.base, {http.Client? client}) : _client = client ?? http.Client();

  void close() => _client.close();

  Future<Status> status() async {
    final r = await _client
        .get(Uri.parse('$base/status'))
        .timeout(const Duration(seconds: 3));
    if (r.statusCode != 200) throw 'HTTP ${r.statusCode}';
    return Status.fromJson(jsonDecode(r.body) as Map<String, dynamic>);
  }

  /// Moves to [name], an exit or a node, without a restart: the core reaches
  /// it beside the one in use and moves only once it answers (up to 20 s).
  Future<Status> switchExit(String name) async {
    final r = await _client
        .post(Uri.parse('$base/switch?exit=${Uri.encodeQueryComponent(name)}'))
        .timeout(const Duration(seconds: 35));
    if (r.statusCode == 202) throw RestartNeeded(r.body.trim());
    if (r.statusCode != 200) {
      throw r.body.trim().isEmpty ? 'HTTP ${r.statusCode}' : r.body.trim();
    }
    return Status.fromJson(jsonDecode(r.body) as Map<String, dynamic>);
  }

  /// Sets [lane] to the node [exit], without a restart: its new connections
  /// go there once the node answers, and nothing changes if it does not.
  Future<Status> switchLane(String lane, String exit) async {
    final r = await _client
        .post(Uri.parse('$base/switch?exit=${Uri.encodeQueryComponent(exit)}'
            '&lane=${Uri.encodeQueryComponent(lane)}'))
        .timeout(const Duration(seconds: 35));
    if (r.statusCode != 200) {
      throw r.body.trim().isEmpty ? 'HTTP ${r.statusCode}' : r.body.trim();
    }
    return Status.fromJson(jsonDecode(r.body) as Map<String, dynamic>);
  }

  /// Records [name], a node in the configuration that the running yamabiko
  /// cannot move to, as the one it starts on. Returns what the core said.
  Future<String> startOn(String name) async {
    final r = await _client
        .post(Uri.parse('$base/switch?exit=${Uri.encodeQueryComponent(name)}'))
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 202) {
      throw r.body.trim().isEmpty ? 'HTTP ${r.statusCode}' : r.body.trim();
    }
    return r.body.trim();
  }

  Future<Map<String, dynamic>> getFields() async {
    final r = await _client
        .get(Uri.parse('$base/config/fields'))
        .timeout(const Duration(seconds: 5));
    if (r.statusCode != 200) throw 'HTTP ${r.statusCode} ${r.body}';
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  Future<String> saveFields(Map<String, dynamic> f) async {
    final r = await _client
        .post(Uri.parse('$base/config/fields'),
            headers: {'Content-Type': 'application/json'}, body: jsonEncode(f))
        .timeout(const Duration(seconds: 8));
    if (r.statusCode != 200) {
      throw r.body.trim().isEmpty ? 'HTTP ${r.statusCode}' : r.body.trim();
    }
    return r.body.trim();
  }

  Future<String> getRaw() async {
    final r = await _client
        .get(Uri.parse('$base/config'))
        .timeout(const Duration(seconds: 5));
    if (r.statusCode != 200) throw 'HTTP ${r.statusCode}';
    return r.body;
  }

  Future<String> saveRaw(String toml) async {
    final r = await _client
        .post(Uri.parse('$base/config'),
            headers: {'Content-Type': 'text/plain'}, body: toml)
        .timeout(const Duration(seconds: 8));
    if (r.statusCode != 200) {
      throw r.body.trim().isEmpty ? 'HTTP ${r.statusCode}' : r.body.trim();
    }
    return r.body.trim();
  }

  Future<String> importSubscription(String url) async {
    final r = await _client
        .post(Uri.parse(
            '$base/subscription?url=${Uri.encodeQueryComponent(url)}'))
        .timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) {
      throw r.body.trim().isEmpty ? 'HTTP ${r.statusCode}' : r.body.trim();
    }
    return r.body.trim();
  }

  Future<List<dynamic>> connections() async {
    final r = await _client
        .get(Uri.parse('$base/connections'))
        .timeout(const Duration(seconds: 5));
    if (r.statusCode != 200) throw 'HTTP ${r.statusCode}';
    return (jsonDecode(r.body) as List?) ?? const [];
  }

  /// Asks yamabiko to stop, as an interrupt would; it puts the routes back
  /// and exits.
  Future<void> quit() async {
    final r = await _client
        .post(Uri.parse('$base/quit'))
        .timeout(const Duration(seconds: 5));
    if (r.statusCode != 200) {
      throw r.body.trim().isEmpty ? 'HTTP ${r.statusCode}' : r.body.trim();
    }
  }

  /// Which way names have been going, and why (GET /names).
  Future<NamesReport> names() async {
    final r = await _client
        .get(Uri.parse('$base/names'))
        .timeout(const Duration(seconds: 5));
    if (r.statusCode != 200) throw 'HTTP ${r.statusCode}';
    return NamesReport.fromJson(jsonDecode(r.body) as Map<String, dynamic>);
  }

  /// Which way a name would go, asking nobody (GET /names/try).
  Future<(String, String)> tryName(String name) async {
    final r = await _client
        .get(
            Uri.parse('$base/names/try?name=${Uri.encodeQueryComponent(name)}'))
        .timeout(const Duration(seconds: 5));
    if (r.statusCode != 200) {
      throw r.body.trim().isEmpty ? 'HTTP ${r.statusCode}' : r.body.trim();
    }
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    return ('${j['verdict'] ?? ''}', '${j['by'] ?? ''}');
  }

  /// The lines yamabiko logged after the one numbered [after].
  Future<LogPage> logs(int after) async {
    final r = await _client
        .get(Uri.parse('$base/logs?after=$after'))
        .timeout(const Duration(seconds: 5));
    if (r.statusCode != 200) throw 'HTTP ${r.statusCode}';
    return LogPage.fromJson(jsonDecode(r.body) as Map<String, dynamic>);
  }

  /// The keys devices give at the SOCKS5 entry (GET /socks/keys); with a
  /// [method] of POST or DELETE, after making or revoking the key [name].
  Future<DeviceKeys> socksKeys([String method = 'GET', String? name]) async {
    final uri = Uri.parse(name == null
        ? '$base/socks/keys'
        : '$base/socks/keys?name=${Uri.encodeQueryComponent(name)}');
    final r = await (switch (method) {
      'POST' => _client.post(uri),
      'DELETE' => _client.delete(uri),
      _ => _client.get(uri),
    })
        .timeout(const Duration(seconds: 8));
    if (r.statusCode != 200) {
      throw r.body.trim().isEmpty ? 'HTTP ${r.statusCode}' : r.body.trim();
    }
    return DeviceKeys.fromJson(jsonDecode(r.body) as Map<String, dynamic>);
  }

  /// The [link]-th link of the key [name] as a QR code, a PNG (GET /socks/qr).
  Future<Uint8List> socksQr(String name, int link) async {
    final r = await _client
        .get(Uri.parse(
            '$base/socks/qr?name=${Uri.encodeQueryComponent(name)}&i=$link'))
        .timeout(const Duration(seconds: 8));
    if (r.statusCode != 200) {
      throw r.body.trim().isEmpty ? 'HTTP ${r.statusCode}' : r.body.trim();
    }
    return r.bodyBytes;
  }

  Future<List<dynamic>> testNodes() async {
    final r = await _client
        .get(Uri.parse('$base/nodes'))
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) throw 'HTTP ${r.statusCode} ${r.body}';
    return (jsonDecode(r.body) as List?) ?? const [];
  }
}

// ---------------------------------------------------------------------------
// Connections — live OS connection table (which app, where to)
// ---------------------------------------------------------------------------

class ConnectionsView extends StatefulWidget {
  final Api api;
  const ConnectionsView({super.key, required this.api});
  @override
  State<ConnectionsView> createState() => _ConnectionsViewState();
}

class _ConnectionsViewState extends State<ConnectionsView> {
  List<Map<String, dynamic>> _conns = [];
  final TextEditingController _find = TextEditingController();
  String? _error;
  Timer? _timer;
  bool _polling = false;

  @override
  void initState() {
    super.initState();
    _poll();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _find.dispose();
    super.dispose();
  }

  /// The connections whose program, protocol or either address has the text
  /// being looked for in it; all of them when nothing is.
  List<Map<String, dynamic>> get _shown {
    final want = _find.text.trim().toLowerCase();
    if (want.isEmpty) return _conns;
    return _conns
        .where((c) => ['app', 'proto', 'local', 'remote']
            .any((k) => '${c[k] ?? ''}'.toLowerCase().contains(want)))
        .toList();
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    try {
      final raw = await widget.api.connections();
      final rows = raw
          .map((e) => (e as Map).cast<String, dynamic>())
          .toList(growable: false);
      rows.sort((a, b) {
        final an = (a['app'] ?? '') as String, bn = (b['app'] ?? '') as String;
        if (an.isEmpty != bn.isEmpty) return an.isEmpty ? 1 : -1;
        return an.compareTo(bn);
      });
      if (mounted) {
        setState(() {
          _conns = rows;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      _polling = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: BarHeading(tr('Connections'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(
                        _error ??
                            (shown.length == _conns.length
                                ? tr('{n} open', {'n': _conns.length})
                                : tr('{shown} of {n} open', {
                                    'shown': shown.length,
                                    'n': _conns.length
                                  })),
                        key: const ValueKey('conn-count'),
                        style: TextStyle(
                            fontSize: 12,
                            color: _error != null
                                ? context.stopped
                                : context.inkSoft)),
                    const SizedBox(width: 14),
                    SizedBox(
                      width: 220,
                      height: 34,
                      child: TextField(
                        key: const ValueKey('conn-find'),
                        controller: _find,
                        onChanged: (_) => setState(() {}),
                        style: const TextStyle(fontSize: 13),
                        decoration: InputDecoration(
                            isDense: true,
                            prefixIcon: const Icon(Icons.search, size: 16),
                            prefixIconConstraints: const BoxConstraints(
                                minWidth: 32, minHeight: 0),
                            hintText: tr('Program or address'),
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 8)),
                      ),
                    ),
                  ]))),
        ]),
        Expanded(
          child: Card(
            child: shown.isEmpty
                ? Center(
                    child: Text(
                        _conns.isEmpty
                            ? tr('no attributable connections')
                            : tr('none of them has that in it'),
                        style: TextStyle(color: context.inkFaint)))
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: shown.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (ctx, i) {
                      final c = shown[i];
                      final app = (c['app'] ?? '') as String;
                      final proto = (c['proto'] ?? '') as String;
                      final local = (c['local'] ?? '') as String;
                      final remote = (c['remote'] ?? '') as String;
                      return ListTile(
                        dense: true,
                        leading: SizedBox(
                          width: 30,
                          child: Text(proto,
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: context.lineColor)),
                        ),
                        title: Text(app.isEmpty ? '—' : app,
                            style: const TextStyle(fontSize: 13)),
                        subtitle: Text(
                            remote.isEmpty ? local : '$local  →  $remote',
                            style: TextStyle(
                                fontSize: 11, color: context.inkSoft)),
                      );
                    },
                  ),
          ),
        ),
      ]),
    );
  }
}

/// A core too old to move between nodes without a restart said so.
class RestartNeeded implements Exception {
  final String note;
  RestartNeeded(this.note);
}

class Status {
  final String active;
  final List<String> exits;
  final Map<String, dynamic> stats;
  final List<dynamic> hops;
  final List<Track> tracks; // the session's paths, when it has more than one

  /// Exits or nodes moved from whose connections are finishing there.
  final Map<String, int> finishing;

  /// What the move that answered with this status did (POST /switch).
  final Map<String, dynamic>? moved;

  /// The lanes of the configuration, each set to a node of its own.
  final List<Lane> lanes;
  Status(this.active, this.exits, this.stats, this.hops,
      [this.tracks = const [],
      this.finishing = const {},
      this.moved,
      this.lanes = const []]);

  /// The application's bytes through the tunnel since the core started.
  int get bytesUp => _i(stats['bytes_up']);
  int get bytesDown => _i(stats['bytes_down']);

  /// The session has moved to its post-quantum keys.
  bool get secured => stats['secured'] == true;

  factory Status.fromJson(Map<String, dynamic> j) {
    final stats = (j['stats'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    return Status(
      (j['active'] as String?) ?? '',
      ((j['exits'] as List?) ?? const []).map((e) => e.toString()).toList(),
      stats,
      (stats['hops'] as List?) ?? const [],
      ((j['paths'] as List?) ?? const [])
          .map((e) => Track.fromJson((e as Map).cast<String, dynamic>()))
          .toList(),
      {
        for (final f in ((j['finishing'] as List?) ?? const []))
          if (f is Map && f['name'] is String)
            f['name'] as String: (f['connections'] as num?)?.toInt() ?? 0,
      },
      (j['moved'] as Map?)?.cast<String, dynamic>(),
      ((j['lanes'] as List?) ?? const [])
          .map((e) => Lane.fromJson((e as Map).cast<String, dynamic>()))
          .toList(),
    );
  }
}

/// A time the core wrote (RFC 3339) as this machine's date and time of day, or
/// "never" when there is none to read.
String whenText(String rfc3339) {
  final t = DateTime.tryParse(rfc3339)?.toLocal();
  if (t == null) return tr('never');
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

double _d(dynamic v) => (v as num?)?.toDouble() ?? 0;
int _i(dynamic v) => (v as num?)?.toInt() ?? 0;

// ---------------------------------------------------------------------------
// Shell with navigation
// ---------------------------------------------------------------------------

class HomeShell extends StatefulWidget {
  /// The core to talk to; the one at [controlBase] unless a test supplies its own.
  final Api? api;

  /// The clock rates are measured by; a test supplies one it can move.
  final DateTime Function() now;

  /// yamabiko itself, when it is installed beside the panel and can be started
  /// from here. Looked for at start unless a test supplies its own.
  final CoreLauncher? launcher;
  final bool findLauncher;

  /// The window's controls when the panel's top bar is its title bar; null
  /// when the system draws one.
  final WindowControls? window;
  const HomeShell(
      {super.key,
      this.api,
      this.now = DateTime.now,
      this.launcher,
      this.findLauncher = true,
      this.window});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell>
    with TrayListener, WindowListener {
  late final Api _api = widget.api ?? Api(controlBase);
  int _index = 0;
  Status? _status;
  String? _error;
  bool _switching = false;
  String? _pending; // exit we are switching TO (drives the chip spinner)
  String? _laneBusy; // the lane being set to another node
  Timer? _timer;
  bool _polling = false;
  // What the last check of every exit found, by exit as the core names it.
  Map<String, NodeCheck> _checks = const {};
  // The names it checked, in the configuration's order: with nodes, more of
  // them than the one exit yamabiko is running on.
  List<String> _checked = const [];
  bool _checking = false;
  DateTime? _checkedAt;
  // The rates between the last two polls, in bytes a second.
  double? _rateUp, _rateDown;
  DateTime? _polledAt;
  // The rates of the last two minutes, (down, up), for the chart.
  final List<(double, double)> _history = [];
  static const _historyLength = 120;
  int _misses = 0; // polls in a row that got no answer
  late final CoreLauncher? _launcher =
      widget.launcher ?? (widget.findLauncher ? CoreLauncher.find() : null);
  bool _starting = false;
  bool _stopping = false;
  // yamabiko was stopped from here: the board says that, not that it failed.
  bool _stoppedHere = false;
  // Settings were saved that yamabiko reads only when it starts.
  bool _restartDue = false;

  /// Stops yamabiko and waits for it to be gone. True when it is.
  Future<bool> _stopCore() async {
    if (_stopping) return false;
    setState(() => _stopping = true);
    var gone = false;
    try {
      await _api.quit();
      for (var i = 0; i < 25 && mounted && !gone; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        try {
          await _api.status();
        } catch (_) {
          gone = true;
        }
      }
      if (!gone && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('yamabiko was asked to stop and still answers'))));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                tr('yamabiko could not be stopped: {error}', {'error': e}))));
      }
    }
    if (mounted) {
      setState(() {
        _stopping = false;
        if (gone) {
          _forget();
          _stoppedHere = true;
          _restartDue = false;
        }
      });
    }
    return gone;
  }

  /// Stops yamabiko and starts it again, which is how it takes new settings.
  Future<void> _restartCore() async {
    if (_launcher == null) return;
    if (!await _stopCore()) return;
    // Let the old one finish closing its adapter and ports.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await _startCore();
  }

  /// Drops what was known of a core that is gone.
  void _forget() {
    _status = null;
    _rateUp = _rateDown = null;
    _polledAt = null;
    _history.clear();
    _checks = const {};
    _checked = const [];
    _checkedAt = null;
  }

  /// Starts yamabiko and reports its startup log if the control plane stays down.
  Future<void> _startCore() async {
    final launcher = _launcher;
    if (launcher == null || _starting) return;
    setState(() => _starting = true);
    try {
      await launcher.start();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                tr('yamabiko could not be started: {error}', {'error': e}))));
      }
    }
    for (var i = 0; i < 24 && mounted && _status == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await _poll();
    }
    if (mounted && _status == null) {
      final detail = await launcher.startupOutput() ??
          'no control response from 127.0.0.1:9301 after 12 seconds';
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            duration: const Duration(seconds: 12),
            content: Text(tr('yamabiko could not be started: {error}',
                {'error': detail}))));
      }
    }
    if (mounted) setState(() => _starting = false);
  }

  @override
  void initState() {
    super.initState();
    if (_desktopReady) {
      trayManager.addListener(this);
      windowManager.addListener(this);
    }
    _poll().then((_) => _checkExits());
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
  }

  /// Asks the core to try every exit once: a handshake each, so this is done
  /// when the panel opens and when asked, not on a timer.
  Future<void> _checkExits() async {
    if (_checking || _status == null) return;
    setState(() => _checking = true);
    try {
      final res = await _api.testNodes();
      final checks = <String, NodeCheck>{};
      final names = <String>[];
      for (final e in res) {
        final c = NodeCheck.fromJson((e as Map).cast<String, dynamic>());
        checks[c.name] = c;
        checks[c.server] = c;
        if (c.name.isNotEmpty) names.add(c.name);
      }
      if (mounted) {
        setState(() {
          _checked = names;
          _checks = checks;
          _checkedAt = DateTime.now();
        });
      }
    } catch (_) {
      /* the board keeps its last marks */
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  void dispose() {
    if (_desktopReady) {
      trayManager.removeListener(this);
      windowManager.removeListener(this);
    }
    _timer?.cancel();
    if (widget.api == null) _api.close();
    super.dispose();
  }

  // --- system tray / window-to-tray ---
  @override
  void onWindowMaximize() => _windowMaximized.value = true;

  @override
  void onWindowUnmaximize() => _windowMaximized.value = false;

  @override
  void onWindowClose() async {
    await windowManager.hide(); // minimise to tray instead of quitting
  }

  @override
  void onTrayIconMouseDown() {
    windowManager.show();
    windowManager.focus();
  }

  @override
  void onTrayIconRightMouseDown() {
    trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem item) async {
    switch (item.key) {
      case 'show':
        await windowManager.show();
        await windowManager.focus();
        break;
      case 'startup':
        try {
          if (await launchAtStartup.isEnabled()) {
            await launchAtStartup.disable();
          } else {
            await launchAtStartup.enable();
          }
        } catch (_) {}
        await rebuildTrayMenu();
        break;
      case 'quit':
        await windowManager.setPreventClose(false);
        await windowManager.close();
        break;
    }
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    try {
      final s = await _api.status();
      final now = widget.now();
      if (mounted) {
        setState(() {
          final prev = _status;
          final secs = _polledAt == null
              ? 0.0
              : now.difference(_polledAt!).inMicroseconds / 1e6;
          // A core that was restarted counts from nothing again: no rate then,
          // rather than a negative one.
          if (prev != null &&
              secs > 0.2 &&
              s.bytesUp >= prev.bytesUp &&
              s.bytesDown >= prev.bytesDown) {
            _rateUp = (s.bytesUp - prev.bytesUp) / secs;
            _rateDown = (s.bytesDown - prev.bytesDown) / secs;
            _history.add((_rateDown!, _rateUp!));
            if (_history.length > _historyLength) _history.removeAt(0);
          } else {
            _rateUp = _rateDown = null;
          }
          _polledAt = now;
          _status = s;
          _error = null;
          _misses = 0;
          _stoppedHere = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '$e';
          // One missed answer is a hiccup; three in a row and the figures on
          // the board are no longer anyone's: take them down.
          if (++_misses >= 3 && _status != null) _forget();
        });
      }
    } finally {
      _polling = false;
    }
  }

  Future<void> _switchTo(String name) async {
    if (_switching || name == _status?.active) return;
    setState(() {
      _switching = true;
      _pending = name;
    });
    try {
      final s = await _api.switchExit(name);
      if (mounted) {
        setState(() => _status = s);
        final m = s.moved;
        if (m != null && m['already'] != true) {
          final took = ((m['took_ms'] as num?) ?? 0) / 1000;
          final carried = (m['carried'] as num?)?.toInt() ?? 0;
          final from = exitParts('${m['from'] ?? ''}').$1;
          final to = exitParts(name).$1;
          final args = {
            'name': to,
            'secs': took.toStringAsFixed(1),
            'from': from,
            'n': carried
          };
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              behavior: SnackBarBehavior.floating,
              content: Text(switch (carried) {
                0 => tr('Now at {name}, in {secs} s.', args),
                1 => tr(
                    'Now at {name}, in {secs} s. A connection under way '
                    'finishes at {from}.',
                    args),
                _ => tr(
                    'Now at {name}, in {secs} s. {n} connections under way '
                    'finish at {from}.',
                    args),
              })));
        }
      }
    } on RestartNeeded {
      // An older core moves between nodes only when it starts.
      if (mounted) await _startOn(name);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text('$e'.startsWith('could not reach')
                ? tr('Could not reach {name}: nothing changed.',
                    {'name': exitParts(name).$1})
                : tr('The move failed: {error}', {'error': e}))));
      }
    } finally {
      if (mounted) {
        setState(() {
          _switching = false;
          _pending = null;
        });
      }
    }
  }

  /// Sets a lane to another node.
  Future<void> _setLane(String lane, String exit) async {
    if (_laneBusy != null) return;
    setState(() => _laneBusy = lane);
    try {
      final s = await _api.switchLane(lane, exit);
      if (mounted) {
        setState(() => _status = s);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text(tr('Lane {lane} is now at {name}.',
                {'lane': lane, 'name': exit}))));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text('$e'.startsWith('could not reach')
                ? tr('Could not reach {name}: nothing changed.', {'name': exit})
                : tr('The move failed: {error}', {'error': e}))));
      }
    } finally {
      if (mounted) setState(() => _laneBusy = null);
    }
  }

  /// Moves to a node the running yamabiko cannot switch to: nodes each have
  /// their own password and transport, so this is recorded and takes a restart.
  Future<void> _startOn(String name) async {
    final canRestart = _launcher != null;
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Move to {name}', {'name': name})),
        content: SizedBox(
          width: 400,
          child: Text(canRestart
              ? tr('yamabiko restarts to move between nodes. The tunnel is '
                  'down for a few seconds while it does.')
              : tr(
                  'yamabiko moves between nodes when it starts. This records '
                  '{name} as the node to start on; restart yamabiko to move.',
                  {'name': name})),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(tr('Cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(canRestart
                  ? tr('Restart on {name}', {'name': name})
                  : tr('Record'))),
        ],
      ),
    );
    if (go != true || !mounted) return;
    try {
      await _api.startOn(name);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('could not move: {error}', {'error': e}))));
      }
      return;
    }
    if (canRestart) {
      await _restartCore();
    } else if (mounted) {
      setState(() => _restartDue = true);
    }
  }

  void _pickLook() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Line colour')),
        content: ValueListenableBuilder<Look>(
          valueListenable: look,
          builder: (c, cur, _) => SizedBox(
            width: 380,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (var i = 0; i < kLines.length; i++)
                    _LineChoice(
                        line: kLines[i],
                        selected: i == cur.line,
                        onTap: () => saveLook(Look(i, cur.night))),
                ],
              ),
              const SizedBox(height: 14),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(tr('Night service')),
                subtitle: Text(tr('dark boards')),
                value: cur.night,
                onChanged: (v) => saveLook(Look(cur.line, v)),
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('Close'))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final connected = _status != null && _error == null;
    final Widget body;
    if (_index == 0) {
      body = DashboardView(
        status: _status,
        error: _error,
        switching: _switching,
        pending: _pending,
        onSwitch: _switchTo,
        onLane: _setLane,
        laneBusy: _laneBusy,
        onRetry: _poll,
        checks: _checks,
        checking: _checking,
        checkedAt: _checkedAt,
        onCheck: _checkExits,
        checked: _checked,
        onStartOn: _stopping || _starting ? null : _startOn,
        rateUp: _rateUp,
        rateDown: _rateDown,
        history: List.of(_history),
        onStart: _launcher == null ? null : _startCore,
        starting: _starting,
        stoppedHere: _stoppedHere,
      );
    } else if (_index == 1) {
      body = AppsView(api: _api, onSaved: _saved);
    } else if (_index == 2) {
      body = NamesView(
          report: _api.names,
          tryName: _api.tryName,
          getFields: _api.getFields,
          saveFields: _api.saveFields,
          onSaved: _saved);
    } else if (_index == 3) {
      body = ConnectionsView(api: _api);
    } else if (_index == 4) {
      body = LogsView(read: _api.logs);
    } else if (_index == 5) {
      body = DevicesView(
          load: _api.socksKeys,
          add: (name) => _api.socksKeys('POST', name),
          revoke: (name) => _api.socksKeys('DELETE', name),
          qr: _api.socksQr);
    } else {
      body = SettingsView(api: _api, onSaved: _saved);
    }
    final tabs = [
      (Icons.train_outlined, tr('Service')),
      (Icons.alt_route, tr('Apps')),
      (Icons.dns_outlined, tr('Names')),
      (Icons.lan_outlined, tr('Connections')),
      (Icons.receipt_long_outlined, tr('Log')),
      (Icons.devices_other_outlined, tr('Devices')),
      (Icons.tune, tr('Settings')),
    ];
    final window = widget.window;
    // Two groups with the bar's free space between them: where to go, and
    // what the core and the panel are set to. The tabs scroll sideways in a
    // window too narrow for them all.
    final bar = Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            // The logo: its lettering is dark, so night service has a copy
            // with the lettering light. It takes no clicks: the window is
            // moved by it as by the empty bar around it.
            IgnorePointer(
              child: Image.asset(
                  context.isNight ? 'assets/logo-night.png' : 'assets/logo.png',
                  key: const ValueKey('logo'),
                  width: 105,
                  height: 64,
                  filterQuality: FilterQuality.medium,
                  semanticLabel: 'yamabiko'),
            ),
            const SizedBox(width: 28),
            Flexible(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  for (var i = 0; i < tabs.length; i++)
                    TopTab(
                        icon: tabs[i].$1,
                        label: tabs[i].$2,
                        selected: _index == i,
                        onTap: () => setState(() => _index = i)),
                ]),
              ),
            ),
          ]),
        ),
        Row(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(width: 12),
          CorePill(
            connected,
            busy: _stopping
                ? tr('Stopping')
                : (_starting ? tr('Starting') : null),
            onStop: connected ? _stopCore : null,
            onRestart: connected && _launcher != null ? _restartCore : null,
          ),
          const SizedBox(width: 6),
          // Each language is offered in its own words, so that someone who
          // cannot read the one shown can still find theirs. A choice
          // applies at once.
          PopupMenuButton<Lang>(
            key: const ValueKey('lang-menu'),
            icon: const Icon(Icons.translate),
            tooltip: tr('Language'),
            onSelected: saveLang,
            itemBuilder: (context) => [
              for (final l in Lang.values)
                PopupMenuItem<Lang>(
                  key: ValueKey('lang-${l.name}'),
                  value: l,
                  child: Row(children: [
                    SizedBox(
                        width: 26,
                        child: l == lang.value
                            ? Icon(Icons.check,
                                size: 18, color: context.lineColor)
                            : null),
                    Text(langNames[l]!),
                  ]),
                ),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.palette_outlined),
            tooltip: tr('Line colour'),
            onPressed: _pickLook,
          ),
        ]),
      ],
    );
    return Scaffold(
      body: Column(children: [
        // The bar across the top: the name, where to go, and whether the core
        // is answering. Where the window has no title bar of the system's it
        // is the title bar too: its empty parts move the window, and the
        // window's buttons sit in its corner.
        Container(
          decoration: BoxDecoration(
              color: context.board,
              border: Border(bottom: BorderSide(color: context.rule))),
          child: window == null
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(22, 8, 16, 4), child: bar)
              : Stack(children: [
                  Positioned.fill(child: WindowDragArea(window)),
                  // Clear of the window's three buttons, 46 wide each.
                  Padding(
                      padding: const EdgeInsets.fromLTRB(22, 8, 146, 4),
                      child: bar),
                  Positioned(top: 0, right: 0, child: CaptionButtons(window)),
                ]),
        ),
        if (_restartDue && connected)
          RestartNotice(
            onRestart: _launcher == null || _stopping || _starting
                ? null
                : _restartCore,
            onDismiss: () => setState(() => _restartDue = false),
          ),
        Expanded(child: body),
      ]),
    );
  }

  void _saved() {
    if (mounted) setState(() => _restartDue = true);
  }
}

/// What a check of one exit found.
class NodeCheck {
  final String name;
  final String server;
  final bool ok;
  final int rttMs;
  const NodeCheck(this.name, this.server, this.ok, this.rttMs);

  factory NodeCheck.fromJson(Map<String, dynamic> j) => NodeCheck(
        (j['name'] ?? '').toString(),
        (j['server'] ?? '').toString(),
        j['ok'] == true,
        (j['rtt_ms'] as num?)?.toInt() ?? 0,
      );

  /// An exit that answers within this is running normally; slower is a delay.
  static const slowMs = 400;

  Service get service => !ok
      ? Service.suspended
      : (rttMs >= slowMs ? Service.delayed : Service.normal);

  String get detail => ok ? '$rttMs ms' : tr('no answer');
}

class _LineChoice extends StatelessWidget {
  final Line line;
  final bool selected;
  final VoidCallback onTap;
  const _LineChoice(
      {required this.line, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 118,
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color: selected ? line.color : context.rule,
                  width: selected ? 2 : 1)),
          child: Row(children: [
            Container(
                width: 8,
                height: 30,
                decoration: BoxDecoration(
                    color: line.color, borderRadius: BorderRadius.circular(3))),
            const SizedBox(width: 9),
            // Cut short rather than overflow the tile, should the system's
            // text be scaled up.
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(line.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w700)),
                    Text(line.kana,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10, color: context.inkSoft)),
                  ]),
            ),
          ]),
        ),
      );
}

// ---------------------------------------------------------------------------
// Dashboard
// ---------------------------------------------------------------------------

class DashboardView extends StatelessWidget {
  final Status? status;
  final String? error;
  final bool switching;
  final String? pending;
  final void Function(String) onSwitch;

  /// Sets a lane to a node; [laneBusy] is the lane being set just now.
  final void Function(String lane, String exit)? onLane;
  final String? laneBusy;
  final Future<void> Function() onRetry;
  final Map<String, NodeCheck> checks;
  final bool checking;
  final DateTime? checkedAt;
  final Future<void> Function()? onCheck;

  /// The names the last check covered, in the configuration's order. Those
  /// that are not among the status's exits are nodes yamabiko can start on
  /// but not switch to; [onStartOn] moves to one.
  final List<String> checked;
  final void Function(String name)? onStartOn;
  final double? rateUp,
      rateDown; // bytes a second, once two polls have been made
  /// The rates before these, (down, up), oldest first.
  final List<(double, double)> history;

  /// yamabiko is not answering because it was stopped from this panel.
  final bool stoppedHere;

  /// Starts yamabiko, when the panel knows where it is; null when it does not.
  final Future<void> Function()? onStart;
  final bool starting;
  const DashboardView({
    super.key,
    required this.status,
    required this.error,
    required this.switching,
    required this.pending,
    required this.onSwitch,
    this.onLane,
    this.laneBusy,
    required this.onRetry,
    this.checks = const {},
    this.checking = false,
    this.checkedAt,
    this.onCheck,
    this.checked = const [],
    this.onStartOn,
    this.rateUp,
    this.rateDown,
    this.history = const [],
    this.onStart,
    this.starting = false,
    this.stoppedHere = false,
  });

  @override
  Widget build(BuildContext context) {
    if (status == null) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ServiceMark(Service.suspended, size: 56),
          const SizedBox(height: 14),
          Text(stoppedHere ? tr('Service stopped') : tr('Service suspended'),
              style:
                  const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(
              stoppedHere
                  ? tr('yamabiko was stopped from this panel.')
                  : tr('yamabiko does not answer at\n{address}',
                      {'address': controlBase}),
              textAlign: TextAlign.center,
              style: TextStyle(color: context.inkSoft)),
          if (error != null && !stoppedHere) ...[
            const SizedBox(height: 8),
            Text(error!, style: TextStyle(color: context.stopped)),
          ],
          const SizedBox(height: 18),
          Row(mainAxisSize: MainAxisSize.min, children: [
            if (onStart != null) ...[
              FilledButton.icon(
                  onPressed: starting ? null : onStart,
                  icon: starting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.play_arrow),
                  label: Text(tr('Start service'))),
              const SizedBox(width: 10),
            ],
            OutlinedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
                label: Text(tr('Try again'))),
          ]),
          const SizedBox(height: 16),
          SizedBox(
            width: 460,
            child: Text(
                onStart != null
                    ? tr('Starting it asks for administrator rights when its '
                        'configuration creates a network adapter.')
                    : tr(
                        'Start yamabiko with control = "127.0.0.1:9301" in its '
                        'configuration. Put yamabiko and yamabiko.toml beside '
                        'this panel and it can be started from here.'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: context.inkFaint)),
          ),
        ]),
      );
    }
    final s = status!;
    final st = s.stats;
    final rtt = _d(st['rtt_ms']), minRtt = _d(st['min_rtt_ms']);
    final bw = _d(st['btlbw_mbps']);
    final lo = _i(st['window_lo']), hi = _i(st['window_hi']);
    final running = {for (final e in s.exits) exitParts(e).$1, ...s.exits};
    final elsewhere = [
      for (final name in checked)
        if (!running.contains(name)) name
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(28, 22, 28, 32),
      children: [
        // Every exit and how it is running, as a railway posts its lines.
        Ground(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(tr('Service status'),
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: context.ink)),
              const SizedBox(width: 12),
              Text(
                  checkedAt == null
                      ? tr('not checked yet')
                      : tr('as of {time}', {'time': _clock(checkedAt!)}),
                  style: TextStyle(fontSize: 12, color: context.inkSoft)),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: checking || onCheck == null ? null : onCheck,
                icon: checking
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh, size: 16),
                label: Text(tr('Check')),
              ),
            ]),
            const SizedBox(height: 12),
            Wrap(spacing: 10, runSpacing: 10, children: [
              for (final e in s.exits)
                Builder(builder: (context) {
                  final (name, address) = exitParts(e);
                  final c = checks[name] ?? checks[address] ?? checks[e];
                  return ServiceTile(
                    key: ValueKey('exit:$e'),
                    name: name,
                    service: c?.service ?? Service.unknown,
                    detail: c?.detail ??
                        (e == s.active ? tr('in use') : tr('not checked')),
                    inUse: e == s.active,
                    busy: switching && e == pending,
                    onTap:
                        switching || e == s.active ? null : () => onSwitch(e),
                  );
                }),
              // Nodes in the configuration that this run is not connected
              // through: moving to one takes a restart.
              for (final name in elsewhere)
                ServiceTile(
                  key: ValueKey('node:$name'),
                  name: name,
                  service: checks[name]?.service ?? Service.unknown,
                  detail: tr('{detail} · restart',
                      {'detail': checks[name]?.detail ?? tr('not checked')}),
                  onTap: onStartOn == null ? null : () => onStartOn!(name),
                ),
            ]),
          ]),
        ),
        const SizedBox(height: 18),
        StationSign(
          exits: s.exits,
          active: s.active,
          pending: switching ? pending : null,
          onSwitch: switching ? null : onSwitch,
          address: checks[exitParts(s.active).$1]?.server,
          secured: s.secured,
          finishing: s.finishing,
        ),
        if (s.lanes.isNotEmpty) ...[
          BarHeading(tr('Lanes')),
          LaneBoard(s.lanes, exits: s.exits, busy: laneBusy, onSet: onLane),
        ],
        if (s.tracks.isNotEmpty) ...[
          BarHeading(tr('Tracks'),
              trailing: Text(
                  tr('{n} of {all} in service', {
                    'n': s.tracks.where((t) => t.active).length,
                    'all': s.tracks.length
                  }),
                  style: TextStyle(fontSize: 12, color: context.inkSoft))),
          TrackBoard(s.tracks),
        ],
        BarHeading(tr('Line')),
        RateChart(history),
        const SizedBox(height: 12),
        FigureRow([
          (w) => Figure(
              width: w,
              label: tr('Down'),
              value: rateParts(rateDown).$1,
              unit: rateParts(rateDown).$2,
              note: tr('{amount} in all', {'amount': amount(s.bytesDown)})),
          (w) => Figure(
              width: w,
              label: tr('Up'),
              value: rateParts(rateUp).$1,
              unit: rateParts(rateUp).$2,
              note: tr('{amount} in all', {'amount': amount(s.bytesUp)})),
          (w) => Figure(
              width: w,
              label: tr('Round trip'),
              value: rtt > 0 ? rtt.toStringAsFixed(1) : '—',
              unit: 'ms',
              note: minRtt > 0
                  ? tr('shortest {ms} ms', {'ms': minRtt.toStringAsFixed(1)})
                  : tr('not measured on this session')),
          (w) => Figure(
              width: w,
              label: tr('Capacity'),
              value: bw > 0 ? bw.toStringAsFixed(1) : '—',
              unit: 'Mbit/s'),
          (w) => Figure(
              width: w,
              label: tr('Lost inbound'),
              value: _d(st['loss_pct']).toStringAsFixed(2),
              unit: '%'),
          (w) => Figure(
              width: w,
              label: tr('Repaired'),
              value: '${_i(st['recovered'])}',
              unit: tr('of {n}', {'n': _i(st['delivered'])})),
          (w) => Figure(
              width: w,
              label: tr('Sizes dropped'),
              value: lo == 0 && hi == 0 ? tr('none') : '$lo–$hi',
              unit: lo == 0 && hi == 0 ? '' : 'B'),
          (w) => Figure(
              width: w,
              label: tr('Largest datagram'),
              value: '${_i(st['max_wire'])}',
              unit: 'B'),
        ]),
        if (s.hops.isNotEmpty) ...[
          BarHeading(tr('Route')),
          LineMap([
            Stop(tr('here'), ''),
            for (final h in s.hops)
              () {
                final m = (h as Map).cast<String, dynamic>();
                return Stop(
                    tr('hop {n}', {'n': _i(m['hop'])}),
                    '${_d(m['min_rtt_ms']).toStringAsFixed(0)} ms · '
                    '${tr('{pct} % lost', {
                          'pct': _d(m['loss_pct']).toStringAsFixed(1)
                        })}');
              }(),
          ]),
        ],
      ],
    );
  }

  static String _clock(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

// ---------------------------------------------------------------------------
// Settings — structured form (+ raw TOML)
// ---------------------------------------------------------------------------

const _textKeys = [
  'active',
  'tun_addr',
  'tun',
  'tcp_sni',
  'socks_listen',
  'window',
  'keepalive',
  'report',
  'autotune',
  'control',
  'metrics'
];
const _numKeys = ['tun_mtu', 'mtu', 'fec_gen', 'fec_min', 'paths'];

class SettingsView extends StatefulWidget {
  final Api api;

  /// Called when settings were written that yamabiko reads when it starts.
  final VoidCallback? onSaved;
  const SettingsView({super.key, required this.api, this.onSaved});
  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  final Map<String, TextEditingController> _tc = {};
  final TextEditingController _exits = TextEditingController();
  final TextEditingController _nodes = TextEditingController();
  final TextEditingController _lanes = TextEditingController();
  final TextEditingController _direct = TextEditingController();
  final TextEditingController _rules = TextEditingController();
  final TextEditingController _raw = TextEditingController();
  Map<String, dynamic> _f = {};
  bool _loading = true, _saving = false, _rawMode = false, _rawLoaded = false;
  bool _rawLoading = false;
  String? _routeSelection;
  String? _note;
  bool _noteOk = true;

  @override
  void initState() {
    super.initState();
    for (final k in [..._textKeys, ..._numKeys]) {
      _tc[k] = TextEditingController();
    }
    _load();
  }

  @override
  void dispose() {
    for (final c in _tc.values) {
      c.dispose();
    }
    _exits.dispose();
    _nodes.dispose();
    _lanes.dispose();
    _direct.dispose();
    _rules.dispose();
    _raw.dispose();
    super.dispose();
  }

  /// Reads the configuration into the form. [keepNote] leaves the line under
  /// the form saying what it says: the result of what led to this reload.
  Future<void> _load({bool keepNote = false}) async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final f = await widget.api.getFields();
      if (!mounted) return;
      _f = f;
      for (final k in _textKeys) {
        _tc[k]!.text = (f[k] ?? '').toString();
      }
      for (final k in _numKeys) {
        _tc[k]!.text = '${_i(f[k])}';
      }
      _exits.text = ((f['exits'] as List?) ?? const []).join('\n');
      _nodes.text = ((f['nodes'] as List?) ?? const []).join('\n');
      _lanes.text = [
        for (final e in ((f['lanes'] as Map?) ?? const {}).entries)
          '${e.key} = ${e.value}'
      ].join('\n');
      _direct.text = ((f['direct'] as List?) ?? const []).join('\n');
      _rules.text = ((f['route_rules'] as List?) ?? const []).join('\n');
      _routeSelection = null;
      setState(() {
        _loading = false;
        if (!keepNote) _note = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _note = tr('load failed: {error}', {'error': e});
        _noteOk = false;
      });
    }
  }

  List<String> _lines(TextEditingController c) => c.text
      .split('\n')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final out = Map<String, dynamic>.from(_f);
      for (final k in _textKeys) {
        out[k] = _tc[k]!.text.trim();
      }
      for (final k in _numKeys) {
        final value = int.tryParse(_tc[k]!.text.trim());
        if (value == null) {
          throw FormatException(tr('{key} must be an integer', {'key': k}));
        }
        out[k] = value;
      }
      out['exits'] = _lines(_exits);
      out['nodes'] = _lines(_nodes);
      final lanes = <String, String>{};
      for (final line in _lines(_lanes)) {
        final at = line.indexOf('=');
        final name = at < 0 ? '' : line.substring(0, at).trim();
        final node =
            at < 0 ? '' : line.substring(at + 1).trim().replaceAll('"', '');
        if (name.isEmpty || node.isEmpty) {
          throw FormatException(
              tr('"{line}" is not a lane: write name = node', {'line': line}));
        }
        lanes[name] = node;
      }
      if (lanes.isEmpty) {
        out.remove('lanes');
      } else {
        out['lanes'] = lanes;
      }
      out['direct'] = _lines(_direct);
      out['route_rules'] = _lines(_rules);
      final note = await widget.api.saveFields(out);
      widget.onSaved?.call();
      if (!mounted) return;
      setState(() {
        _note = note.isEmpty ? tr('saved') : note;
        _noteOk = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _note = '$e';
        _noteOk = false;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _enterRaw() async {
    if (_rawLoading || _saving) return;
    setState(() {
      _rawMode = true;
      _rawLoaded = false;
      _rawLoading = true;
      _note = null;
    });
    try {
      final raw = await widget.api.getRaw();
      if (!mounted) return;
      _raw.text = raw;
      setState(() => _rawLoaded = true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _note = tr('load failed: {error}', {'error': e});
        _noteOk = false;
      });
    } finally {
      if (mounted) setState(() => _rawLoading = false);
    }
  }

  Future<void> _saveRaw() async {
    if (!_rawLoaded || _rawLoading || _saving) return;
    setState(() => _saving = true);
    try {
      final note = await widget.api.saveRaw(_raw.text);
      widget.onSaved?.call();
      if (!mounted) return;
      setState(() {
        _note = note.isEmpty ? tr('saved') : note;
        _noteOk = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _note = '$e';
        _noteOk = false;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _importSub() async {
    // What the configuration remembers of its subscription, if it has one.
    final known = (_f['sub_url'] ?? '').toString();
    final count = ((_f['sub_nodes'] as List?) ?? const []).length;
    final updated = whenText((_f['sub_updated'] ?? '').toString());
    final ctrl = TextEditingController(text: known);
    final url = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Subscription')),
        content: SizedBox(
          width: 460,
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const ValueKey('sub-url'),
                  controller: ctrl,
                  autofocus: known.isEmpty,
                  decoration: InputDecoration(
                      labelText: tr('Address'),
                      hintText: tr('https://… a list of tsubasa:// nodes')),
                ),
                const SizedBox(height: 12),
                if (known.isNotEmpty)
                  Text(
                      count == 1
                          ? tr('1 node from it, last fetched {when}',
                              {'when': updated})
                          : tr('{n} nodes from it, last fetched {when}',
                              {'n': count, 'when': updated}),
                      key: const ValueKey('sub-state'),
                      style: TextStyle(fontSize: 13, color: c.ink)),
                const SizedBox(height: 6),
                Text(
                    tr('Fetching replaces the nodes this subscription gave '
                        'before with the ones it gives now. Nodes added by hand '
                        'stay.'),
                    style: TextStyle(fontSize: 12, color: c.inkSoft)),
              ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c), child: Text(tr('Cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(c, ctrl.text.trim()),
              child: Text(known.isEmpty ? tr('Fetch') : tr('Update'))),
        ],
      ),
    );
    ctrl.dispose();
    if (!mounted) return;
    if (url == null || url.isEmpty) return;
    setState(() {
      _note = tr('fetching the subscription…');
      _noteOk = true;
    });
    try {
      final res = await widget.api.importSubscription(url);
      widget.onSaved?.call();
      if (!mounted) return;
      setState(() {
        _note = res.isEmpty ? tr('fetched') : res;
        _noteOk = true;
      });
      await _load(keepNote: true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _note = tr(
              'the subscription could not be fetched: {error}', {'error': e});
          _noteOk = false;
        });
      }
    }
  }

  Future<void> _testNodes() async {
    setState(() {
      _note = tr('testing nodes…');
      _noteOk = true;
    });
    try {
      final res = await widget.api.testNodes();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(tr('Service status')),
          content: SizedBox(
            width: 360,
            child: res.isEmpty
                ? Text(tr('no nodes configured'))
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: res.map((e) {
                      final n = (e as Map).cast<String, dynamic>();
                      final ok = (n['ok'] ?? false) as bool;
                      return ListTile(
                        dense: true,
                        leading: ServiceMark(
                            ok ? Service.normal : Service.suspended,
                            size: 20),
                        title: Text('${n['name'] ?? n['server']}'),
                        trailing: Text(
                            ok ? '${n['rtt_ms']} ms' : tr('no answer'),
                            style: const TextStyle(fontSize: 12)),
                      );
                    }).toList(),
                  ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c), child: Text(tr('Close'))),
          ],
        ),
      );
      if (mounted) setState(() => _note = null);
    } catch (e) {
      if (mounted) {
        setState(() {
          _note = tr('node test failed: {error}', {'error': e});
          _noteOk = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 18, 28, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          SegmentedButton<bool>(
            segments: [
              ButtonSegment(
                  value: false,
                  label: Text(tr('Form')),
                  icon: const Icon(Icons.tune)),
              ButtonSegment(
                  value: true,
                  label: Text(tr('Raw TOML')),
                  icon: const Icon(Icons.code)),
            ],
            selected: {_rawMode},
            onSelectionChanged: (_saving || _rawLoading)
                ? null
                : (s) {
                    final raw = s.first;
                    if (raw) {
                      _enterRaw();
                    } else {
                      setState(() => _rawMode = false);
                      _load(); // raw edits may have changed the persisted config
                    }
                  },
          ),
          const Spacer(),
          TextButton.icon(
              onPressed:
                  (_loading || _saving || _rawLoading) ? null : _importSub,
              icon: const Icon(Icons.cloud_download_outlined, size: 18),
              label: Text(tr('Subscription'))),
          const SizedBox(width: 8),
          TextButton.icon(
              onPressed:
                  (_loading || _saving || _rawLoading) ? null : _testNodes,
              icon: const Icon(Icons.speed_outlined, size: 18),
              label: Text(tr('Test'))),
          const SizedBox(width: 8),
          if (!_rawMode)
            TextButton.icon(
                onPressed: (_loading || _saving) ? null : _load,
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(tr('Reload'))),
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: (_loading || _saving || (_rawMode && !_rawLoaded))
                ? null
                : (_rawMode ? _saveRaw : _save),
            icon: _saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.save, size: 18),
            label: Text(tr('Save')),
          ),
        ]),
        const SizedBox(height: 12),
        Expanded(child: _rawMode ? _rawEditor() : _form()),
        if (_note != null) ...[
          const SizedBox(height: 10),
          Row(children: [
            Icon(_noteOk ? Icons.check_circle : Icons.error,
                size: 16, color: _noteOk ? context.running : context.stopped),
            const SizedBox(width: 6),
            Expanded(
                child: Text(_note!,
                    style: TextStyle(
                        fontSize: 12,
                        color: _noteOk ? context.inkSoft : context.stopped))),
          ]),
        ],
      ]),
    );
  }

  Widget _rawEditor() => Card(
        child: !_rawLoaded
            ? Center(
                child: _rawLoading
                    ? const CircularProgressIndicator()
                    : TextButton(
                        onPressed: _enterRaw,
                        child: Text(tr('Retry loading config'))))
            : Padding(
                padding: const EdgeInsets.all(12),
                child: TextField(
                  controller: _raw,
                  expands: true,
                  maxLines: null,
                  style: const TextStyle(
                      fontFamily: 'monospace', fontSize: 13, height: 1.4),
                  decoration: const InputDecoration.collapsed(
                      hintText: '# yamabiko.toml'),
                ),
              ),
      );

  Widget _form() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    return ListView(children: [
      _quickSetup(),
      const SizedBox(height: 12),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text(tr('Advanced settings')),
        subtitle: Text(tr('MTU, FEC, transport defaults and custom routes')),
        children: _advancedSetup(),
      ),
      const SizedBox(height: 8),
    ]);
  }

  Widget _quickSetup() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _section(tr('Quick setup')),
          Text(tr('Paste a tsubasa:// share link for each server. The password, '
              'transport and obfuscation settings are carried by the link.'),
              style: TextStyle(fontSize: 12, color: context.inkSoft)),
          const SizedBox(height: 8),
          _nodeList(),
          const SizedBox(height: 12),
          _section(tr('Routing mode')),
          DropdownButtonFormField<String>(
            initialValue: _routeMode(),
            decoration: InputDecoration(
                labelText: tr('How should traffic be routed?'), isDense: true),
            items: [
              DropdownMenuItem(
                  value: 'split', child: Text(tr('Smart split (recommended)'))),
              DropdownMenuItem(
                  value: 'global', child: Text(tr('Global proxy'))),
              DropdownMenuItem(
                  value: 'custom', child: Text(tr('Custom rules'))),
            ],
            onChanged: (v) {
              if (v == null) return;
              setState(() {
                _routeSelection = v;
                if (v == 'split') _f['china_direct'] = true;
                if (v == 'global') _f['china_direct'] = false;
              });
            },
          ),
          const SizedBox(height: 6),
          Text(_routeHint(),
              style: TextStyle(fontSize: 12, color: context.inkSoft)),
        ],
      );

  String _routeMode() {
    if (_routeSelection != null) return _routeSelection!;
    if (_direct.text.trim().isNotEmpty || _rules.text.trim().isNotEmpty) {
      return 'custom';
    }
    return _f['china_direct'] == true ? 'split' : 'global';
  }

  String _routeHint() {
    switch (_routeMode()) {
      case 'global':
        return tr('All IPv4 traffic uses the selected server. IPv6 remains blocked by default.');
      case 'custom':
        return tr('Your advanced CIDR and domain rules are active.');
      default:
        return tr('Mainland China IPs go direct; other IPv4 traffic uses the selected server.');
    }
  }

  List<String> _configuredNodeURIs() {
    final nodes = _lines(_nodes);
    if (nodes.isNotEmpty) return nodes;
    return _lines(_exits);
  }

  String _nodeName(String uri) {
    final parsed = Uri.tryParse(uri);
    if (parsed != null && parsed.fragment.isNotEmpty) return parsed.fragment;
    if (parsed != null && parsed.host.isNotEmpty) {
      return parsed.hasPort ? '${parsed.host}:${parsed.port}' : parsed.host;
    }
    final eq = uri.indexOf('=');
    return eq > 0 ? uri.substring(0, eq).trim() : uri;
  }

  String _nodeSummary(String uri) {
    final parsed = Uri.tryParse(uri);
    if (parsed == null || parsed.host.isEmpty) return uri;
    final transport = parsed.queryParameters['transport'] ?? 'udp';
    final address = parsed.hasPort ? '${parsed.host}:${parsed.port}' : parsed.host;
    return '$address · $transport';
  }

  Widget _nodeList() {
    final nodes = _configuredNodeURIs();
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          children: [
            if (nodes.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(tr('No server nodes yet. Add a share link or import a subscription.'),
                    style: TextStyle(color: context.inkSoft)),
              )
            else
              for (final uri in nodes)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Radio<String>(
                    value: _nodeName(uri),
                    groupValue: (_f['active'] ?? '').toString().isEmpty
                        ? _nodeName(nodes.first)
                        : _f['active'].toString(),
                    onChanged: (name) => setState(() => _f['active'] = name),
                  ),
                  title: Text(_nodeName(uri)),
                  subtitle: Text(_nodeSummary(uri),
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: IconButton(
                    tooltip: tr('Remove'),
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => setState(() {
                      final kept = nodes.where((n) => n != uri).toList();
                      final target = _lines(_nodes).isNotEmpty ? _nodes : _exits;
                      target.text = kept.join('\n');
                      if (kept.isEmpty) {
                        _f['active'] = '';
                      } else if (_f['active'] == _nodeName(uri)) {
                        _f['active'] = _nodeName(kept.first);
                      }
                    }),
                  ),
                ),
            const SizedBox(height: 4),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _addNode,
                  icon: const Icon(Icons.add_link, size: 18),
                  label: Text(tr('Add share link')),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _addNodeFromClipboard,
                  icon: const Icon(Icons.content_paste_go_outlined, size: 18),
                  label: Text(tr('Add from clipboard')),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _importSub,
                icon: const Icon(Icons.cloud_download_outlined, size: 18),
                label: Text(tr('Import subscription')),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _addNode() async {
    final ctrl = TextEditingController();
    final uri = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Add server node')),
        content: SizedBox(
          width: 520,
          child: TextField(
            controller: ctrl,
            autofocus: true,
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(
                labelText: tr('Share link'),
                hintText: 'tsubasa://password@server:15300#Tokyo'),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c), child: Text(tr('Cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(c, ctrl.text.trim()),
              child: Text(tr('Add'))),
        ],
      ),
    );
    ctrl.dispose();
    if (!mounted || uri == null || uri.isEmpty) return;
    _addNodeLinks(uri);
  }

  Future<void> _addNodeFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted) return;
      final text = data?.text?.trim() ?? '';
      if (text.isEmpty) {
        setState(() {
          _note = tr('Clipboard has no text to add.');
          _noteOk = false;
        });
        return;
      }
      _addNodeLinks(text);
    } on PlatformException {
      if (!mounted) return;
      setState(() {
        _note = tr('Could not read the clipboard.');
        _noteOk = false;
      });
    }
  }

  void _addNodeLinks(String uri) {
    final links = uri
        .split(RegExp(r'[\r\n]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (links.any((e) => !e.startsWith('tsubasa://'))) {
      setState(() {
        _note = tr('A node must start with tsubasa://');
        _noteOk = false;
      });
      return;
    }
    final old = _lines(_nodes);
    final added = [...old, for (final link in links) if (!old.contains(link)) link];
    setState(() {
      _nodes.text = added.join('\n');
      if ((_f['active'] ?? '').toString().isEmpty && added.isNotEmpty) {
        _f['active'] = _nodeName(added.first);
      }
      _note = tr('Node added. Save to apply it.');
      _noteOk = true;
    });
  }

  List<Widget> _advancedSetup() => [
        _section(tr('Legacy exits and custom routing')),
        _multi(_exits, tr('Legacy exits (one "name=host:port" per line)')),
        _multi(_nodes, tr('Node links (advanced text editor)')),
        _txt('active', tr('Active node'), hint: tr('node name')),
        _multi(_lanes, tr('Lanes (advanced)')),
        _sw('china_direct', tr('Keep China direct'),
            tr('China IPs bypass the tunnel (embedded chnroute)')),
        _multi(_direct, tr('Extra direct CIDRs (one per line)')),
        _multi(_rules, tr('Route rules (advanced)')),
        _section(tr('Interface')),
        Row(children: [
          Expanded(child: _txt('tun_addr', tr('TUN address'), hint: '10.9.0.2/24')),
          const SizedBox(width: 12),
          Expanded(child: _txt('tun', tr('TUN name'))),
        ]),
        Row(children: [
          Expanded(child: _txt('tun_mtu', 'TUN MTU')),
          const SizedBox(width: 12),
          Expanded(child: _txt('mtu', tr('Wire MTU'))),
        ]),
        _section(tr('Transport defaults')),
        _dd('transport', tr('Wire transport'), const ['udp', 'tcp', 'reality', 'quic', 'auto', 'faketcp', 'faketcp-auto']),
        Row(children: [
          Expanded(child: _txt('tcp_sni', 'TCP/TLS SNI', hint: tr('blank = plain TCP'))),
          const SizedBox(width: 12),
          Expanded(child: _txt('socks_listen', tr('SOCKS listen'), hint: tr('blank = TUN mode'))),
        ]),
        _sw('tcp_insecure', tr('TCP insecure TLS'), tr('skip certificate verification for self-signed stream exits')),
        _txt('window', tr('Drop window'), hint: 'auto | LO-HI | none'),
        _dd('policy', tr('Reshape policy'), const ['auto', 'padup', 'split']),
        _sw('calibrate', tr('Self-calibrate'), tr('discover + track the drop window')),
        _sw('pmtu', tr('PMTU discovery'), tr('find the largest non-fragmenting size')),
        _sw('reorder', tr('Reorder buffer'), tr('resequence tunnel DATA before the inner TCP sees it')),
        _txt('paths', tr('Paths'), hint: tr('1 = one socket; 4 = four source ports, best ones used')),
        _section(tr('Error correction')),
        _sw('fec_enabled', tr('Forward error correction'), tr('recover loss without retransmits (set on both ends)')),
        Row(children: [
          Expanded(child: _txt('fec_gen', tr('Sources / generation'))),
          const SizedBox(width: 12),
          Expanded(child: _txt('fec_min', tr('Baseline repairs'))),
        ]),
        _section(tr('Congestion control')),
        _sw('cc_enabled', tr('Copa pacing'), tr('delay-based, loss-insensitive (both ends)')),
        _sw('cc_compete', tr('Competitive mode'), tr('hold share vs buffer-fillers')),
        _section(tr('Obfuscation')),
        _sw('obfs_enabled', tr('Obfuscation'), tr('PSK-keyed wire (set on both ends)')),
        _dd('obfs_prefix', tr('Obfuscation prefix'), const ['none', 'tls']),
        _section(tr('Tuning and endpoints')),
        _txt('autotune', tr('Autotune interval'), hint: tr('e.g. 30m (blank = off)')),
        _txt('keepalive', tr('Keepalive'), hint: tr('e.g. 15s')),
        _txt('report', tr('Scorecard interval'), hint: tr('e.g. 1h (blank = off)')),
        _txt('control', tr('Control endpoint'), hint: '127.0.0.1:9301'),
        _txt('metrics', tr('Metrics endpoint'), hint: tr('blank = off')),
      ];

  Widget _section(String s) => BarHeading(s);

  Widget _txt(String key, String label, {String hint = ''}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: TextField(
          controller: _tc[key],
          decoration:
              InputDecoration(labelText: label, hintText: hint, isDense: true),
        ),
      );

  Widget _multi(TextEditingController c, String label) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: TextField(
          controller: c,
          minLines: 2,
          maxLines: 5,
          decoration: InputDecoration(labelText: label, isDense: true),
        ),
      );

  Widget _sw(String key, String label, String sub) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: _f[key] == true,
        onChanged: (v) => setState(() => _f[key] = v),
        title: Text(label, style: const TextStyle(fontSize: 14)),
        subtitle:
            Text(sub, style: TextStyle(fontSize: 11, color: context.inkSoft)),
        dense: true,
      );

  Widget _dd(String key, String label, List<String> opts) {
    final cur = (_f[key] ?? opts.first).toString();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: DropdownButtonFormField<String>(
        initialValue: opts.contains(cur) ? cur : opts.first,
        decoration: InputDecoration(labelText: label, isDense: true),
        items: opts
            .map((o) => DropdownMenuItem(value: o, child: Text(o)))
            .toList(),
        onChanged: (v) => setState(() => _f[key] = v),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Per-app routing — 3-column drag board (model B)
// ---------------------------------------------------------------------------

class AppsView extends StatefulWidget {
  final Api api;

  /// Called when the board was written to the configuration.
  final VoidCallback? onSaved;
  const AppsView({super.key, required this.api, this.onSaved});
  @override
  State<AppsView> createState() => _AppsViewState();
}

class _AppsViewState extends State<AppsView> {
  Map<String, dynamic> _f = {};
  final List<String> _direct = [], _smart = [], _proxy = [];
  bool _enabled = false;
  final TextEditingController _dns = TextEditingController(text: '1.1.1.1');
  bool _loading = true, _saving = false;
  String? _note;
  bool _noteOk = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _dns.dispose();
    super.dispose();
  }

  List<String> _strs(dynamic v) =>
      ((v as List?) ?? const []).map((e) => e.toString()).toList();

  Future<void> _load() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final f = await widget.api.getFields();
      if (!mounted) return;
      _f = f;
      _direct
        ..clear()
        ..addAll(_strs(f['apps_direct']));
      _smart
        ..clear()
        ..addAll(_strs(f['apps_smart']));
      _proxy
        ..clear()
        ..addAll(_strs(f['apps_proxy']));
      _enabled = (f['apps_enabled'] as bool?) ?? false;
      _dns.text = (f['apps_smart_dns'] as String?)?.trim().isNotEmpty == true
          ? (f['apps_smart_dns'] as String).trim()
          : '1.1.1.1';
      setState(() {
        _loading = false;
        _note = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _note = tr('load failed: {error}', {'error': e});
        _noteOk = false;
      });
    }
  }

  void _move(String app, List<String> target) {
    setState(() {
      _direct.remove(app);
      _smart.remove(app);
      _proxy.remove(app);
      if (!target.contains(app)) target.add(app);
    });
  }

  void _removeApp(String app) {
    setState(() {
      _direct.remove(app);
      _smart.remove(app);
      _proxy.remove(app);
    });
  }

  Future<void> _addDialog() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Add application')),
        content: TextField(
            controller: ctrl,
            autofocus: true,
            decoration:
                InputDecoration(hintText: tr('executable, e.g. cs2.exe'))),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c), child: Text(tr('Cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(c, ctrl.text.trim()),
              child: Text(tr('Add'))),
        ],
      ),
    );
    ctrl.dispose();
    if (!mounted) return;
    if (name != null && name.isNotEmpty) {
      if (!_direct.contains(name) &&
          !_smart.contains(name) &&
          !_proxy.contains(name)) {
        setState(() => _direct.add(name));
      }
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final out = Map<String, dynamic>.from(_f);
      out['apps_enabled'] = _enabled;
      out['apps_smart_dns'] =
          _dns.text.trim().isEmpty ? '1.1.1.1' : _dns.text.trim();
      out['apps_direct'] = _direct;
      out['apps_smart'] = _smart;
      out['apps_proxy'] = _proxy;
      final note = await widget.api.saveFields(out);
      widget.onSaved?.call();
      if (!mounted) return;
      setState(() {
        _note = note.isEmpty ? tr('saved') : note;
        _noteOk = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _note = '$e';
        _noteOk = false;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 18, 28, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(tr('Routing by application'),
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: context.ink)),
          const Spacer(),
          TextButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(tr('Reload'))),
          const SizedBox(width: 8),
          OutlinedButton.icon(
              onPressed: _addDialog,
              icon: const Icon(Icons.add, size: 18),
              label: Text(tr('Add app'))),
          const SizedBox(width: 8),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: _saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.save, size: 18),
            label: Text(tr('Save')),
          ),
        ]),
        const SizedBox(height: 6),
        Text(
            tr('Drag apps between columns. Direct = bypass tunnel · Smart = '
                'overseas DNS + tunnel · Proxy = fully tunnelled.'),
            style: TextStyle(fontSize: 12, color: context.inkSoft)),
        const SizedBox(height: 10),
        Row(children: [
          Switch(
              value: _enabled, onChanged: (v) => setState(() => _enabled = v)),
          const SizedBox(width: 4),
          Text(_enabled ? tr('Per-app routing ON') : tr('Per-app routing OFF'),
              style: const TextStyle(fontSize: 13)),
          const SizedBox(width: 24),
          Text(tr('Smart DNS'),
              style: TextStyle(fontSize: 12, color: context.inkSoft)),
          const SizedBox(width: 8),
          SizedBox(
            width: 150,
            child: TextField(
              controller: _dns,
              decoration:
                  const InputDecoration(isDense: true, hintText: '1.1.1.1'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
                tr('Smart apps resolve via this overseas resolver (foreign '
                    'IPs). Direct apps bypass the tunnel, straight out the '
                    'physical NIC.'),
                style: TextStyle(fontSize: 11, color: context.inkSoft)),
          ),
        ]),
        const SizedBox(height: 12),
        Expanded(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(
                child: _column(tr('Direct'), tr('bypass tunnel'), _direct,
                    context.inkSoft)),
            const SizedBox(width: 12),
            Expanded(
                child: _column(tr('Smart'), tr('overseas DNS + tunnel'), _smart,
                    context.late)),
            const SizedBox(width: 12),
            Expanded(
                child: _column(tr('Proxy'), tr('fully tunnelled'), _proxy,
                    context.lineColor)),
          ]),
        ),
        if (_note != null) ...[
          const SizedBox(height: 10),
          Row(children: [
            Icon(_noteOk ? Icons.check_circle : Icons.error,
                size: 16, color: _noteOk ? context.running : context.stopped),
            const SizedBox(width: 6),
            Expanded(
                child: Text(_note!,
                    style: TextStyle(
                        fontSize: 12,
                        color: _noteOk ? context.inkSoft : context.stopped))),
          ]),
        ],
      ]),
    );
  }

  Widget _column(String title, String sub, List<String> list, Color accent) {
    return DragTarget<String>(
      onAcceptWithDetails: (d) => _move(d.data, list),
      builder: (ctx, cand, rej) {
        final hot = cand.isNotEmpty;
        return Card(
          color: hot
              ? Color.alphaBlend(accent.withValues(alpha: 0.14), context.board)
              : null,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 2),
              child: Row(children: [
                Container(
                    width: 4,
                    height: 16,
                    decoration: BoxDecoration(
                        color: accent, borderRadius: BorderRadius.circular(2))),
                const SizedBox(width: 8),
                Text(title,
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(width: 8),
                Text('${list.length}',
                    style: TextStyle(fontSize: 12, color: context.inkSoft)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
              child: Text(sub,
                  style: TextStyle(fontSize: 11, color: context.inkSoft)),
            ),
            const Divider(height: 1),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(12),
                child: list.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.only(top: 24),
                        child: Text(tr('drop apps here'),
                            style: TextStyle(
                                fontSize: 12, color: context.inkFaint)))
                    : Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: list.map(_chip).toList()),
              ),
            ),
          ]),
        );
      },
    );
  }

  Widget _chip(String app) => Draggable<String>(
        data: app,
        feedback:
            Material(color: Colors.transparent, child: Chip(label: Text(app))),
        childWhenDragging: Opacity(opacity: 0.3, child: _staticChip(app)),
        child: _staticChip(app),
      );

  Widget _staticChip(String app) => Chip(
        label: Text(app),
        onDeleted: () => _removeApp(app),
        visualDensity: VisualDensity.compact,
      );
}
