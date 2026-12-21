// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
//
// The panel's words, in English, Chinese and Japanese. The English text is its
// own key: tr('Check') is "Check" in English and what a language's table gives
// for it otherwise, so the code reads as the English panel does, and a string
// a table has no entry for still shows, in English. Another language is
// another value of [Lang] and another table in [tables].

import 'dart:io';

import 'package:flutter/widgets.dart';

import 'theme.dart';

/// A language the panel speaks, in the order the picker offers them. The
/// names are the languages' ISO 639-1 codes, which is how a choice is written
/// down.
enum Lang { en, zh, ja }

/// Each language by its own name, as the picker offers it: someone looking for
/// their language finds it written the way they write it.
const Map<Lang, String> langNames = {
  Lang.en: 'English',
  Lang.zh: '中文',
  Lang.ja: '日本語',
};

/// The panel's language: English until another is chosen. Persisted across
/// launches and watched by [LangScope], so a change re-words the running
/// panel at once.
final ValueNotifier<Lang> lang = ValueNotifier<Lang>(Lang.en);

/// The tables, by language. English is the keys themselves and needs none.
const Map<Lang, Map<String, String>> tables = {Lang.zh: zh, Lang.ja: ja};

final _placeholder = RegExp(r'\{(\w+)\}');

/// [english] in the panel's language, with each `{name}` in it replaced by
/// `args['name']`. A placeholder with no value in [args] is left as it is.
String tr(String english, [Map<String, Object?> args = const {}]) {
  final text = tables[lang.value]?[english] ?? english;
  if (args.isEmpty) return text;
  // One pass over the text: a value that itself holds braces is not read as
  // another placeholder.
  return text.replaceAllMapped(_placeholder, (m) {
    final k = m.group(1)!;
    return args.containsKey(k) ? '${args[k]}' : m.group(0)!;
  });
}

/// parseLang reads what saveLang wrote: a language's code. Anything else is
/// null, and the panel is in English.
Lang? parseLang(String text) {
  final code = text.trim();
  for (final l in Lang.values) {
    if (l.name == code) return l;
  }
  return null;
}

/// Sets [lang] to the language chosen in the panel, or to English when none
/// was chosen yet.
Future<void> loadLang() async {
  Lang? chosen;
  try {
    final f = File(settingsFile('lang'));
    if (await f.exists()) chosen = parseLang(await f.readAsString());
  } catch (_) {
    /* English */
  }
  lang.value = chosen ?? Lang.en;
}

/// Sets [lang] and writes it down. The file is a few bytes, written at once:
/// the choice is on disk before the panel draws its next frame.
void saveLang(Lang value) {
  lang.value = value;
  try {
    final f = File(settingsFile('lang'));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(value.name);
  } catch (_) {
    /* best effort: the language still applies to this run */
  }
}

/// LangScope rebuilds everything under it when the language changes. tr()
/// reads [lang] directly, not through the widget tree, so a widget that was
/// not rebuilt -- a const one, or one whose parent passed it nothing new --
/// would keep its old words. This marks every element below for a rebuild,
/// which keeps all their state: the polls, the chart's history, an open dialog.
class LangScope extends StatefulWidget {
  final Widget child;
  const LangScope({super.key, required this.child});

  @override
  State<LangScope> createState() => _LangScopeState();
}

class _LangScopeState extends State<LangScope> {
  @override
  void initState() {
    super.initState();
    lang.addListener(_changed);
  }

  @override
  void dispose() {
    lang.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    void mark(Element e) {
      e.markNeedsBuild();
      e.visitChildren(mark);
    }

    (context as Element).visitChildren(mark);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The Japanese table: each English text the panel shows, and what it shows
/// for it in Japanese.
const Map<String, String> ja = {
  // The bar across the top, the tray and the look.
  'Service': '運行',
  'Apps': 'アプリ',
  'Names': 'ドメイン',
  'Connections': '接続',
  'Log': 'ログ',
  'Settings': '設定',
  'In service': '運行中',
  'No contact': '応答なし',
  'Stopping': '停止中',
  'Starting': '起動中',
  'Restart service': '再起動',
  'Stop service': '運行停止',
  'Line colour': '路線色',
  'Night service': '夜間運行',
  'dark boards': 'ダークモード',
  'Language': '言語',
  'Close': '閉じる',
  'Minimise': '最小化',
  'Maximise': '最大化',
  'Restore': '元に戻す',
  'Show': '表示',
  'Run at startup': 'スタートアップ時に起動',
  'Quit': '終了',
  'Saved. yamabiko takes its settings when it starts.':
      '保存しました。設定は yamabiko の起動時に反映されます。',
  'Saved. Restart yamabiko for the settings to take effect.':
      '保存しました。設定を反映するには yamabiko を再起動してください。',
  'Later': '後で',
  'yamabiko was asked to stop and still answers':
      'yamabiko に停止を要求しましたが、まだ応答しています',
  'yamabiko could not be stopped: {error}': 'yamabiko を停止できませんでした: {error}',
  'yamabiko could not be started: {error}': 'yamabiko を起動できませんでした: {error}',

  // The service page.
  'Service stopped': '運行停止中',
  'Service suspended': '運転見合わせ',
  'yamabiko was stopped from this panel.': 'yamabiko はこのパネルから停止されました。',
  'yamabiko does not answer at\n{address}':
      '次のアドレスで yamabiko が応答しません:\n{address}',
  'Start service': '運行開始',
  'Try again': '再試行',
  'Starting it asks for administrator rights when its configuration creates a network adapter.':
      '設定でネットワークアダプターを作成する場合は、起動時に管理者権限を求めます。',
  'Start yamabiko with control = "127.0.0.1:9301" in its configuration. Put yamabiko and yamabiko.toml beside this panel and it can be started from here.':
      '設定に control = "127.0.0.1:9301" を指定して yamabiko を起動してください。yamabiko と yamabiko.toml をこのパネルと同じフォルダーに置くと、ここから起動できます。',
  'Service status': '運行状況',
  'not checked yet': '未確認',
  'as of {time}': '{time} 現在',
  'Check': '確認',
  'in use': '使用中',
  'not checked': '未確認',
  'no answer': '応答なし',
  '{detail} · restart': '{detail} · 要再起動',
  'Changing to {name} …': '{name} へ乗り換え中…',
  'This session is under its post-quantum keys (ML-KEM-768)':
      'このセッションは耐量子鍵 (ML-KEM-768) で保護されています',
  'Connections begun on {name} finish there; new ones go here.':
      '{name} で始まった接続はそちらで完了し、新しい接続はこちらを通ります。',
  '{name} · 1 connection finishing': '{name} · 接続 1 件が完了待ち',
  '{name} · {n} connections finishing': '{name} · 接続 {n} 件が完了待ち',
  'Now at {name}, in {secs} s.': '{name} に乗り換えました ({secs} 秒)。',
  'Now at {name}, in {secs} s. A connection under way finishes at {from}.':
      '{name} に乗り換えました ({secs} 秒)。進行中の接続 1 件は {from} で完了します。',
  'Now at {name}, in {secs} s. {n} connections under way finish at {from}.':
      '{name} に乗り換えました ({secs} 秒)。進行中の接続 {n} 件は {from} で完了します。',
  'Could not reach {name}: nothing changed.': '{name} に到達できませんでした。変更はありません。',
  'The move failed: {error}': '乗り換えに失敗しました: {error}',
  'Move to {name}': '{name} へ乗り換え',
  'yamabiko restarts to move between nodes. The tunnel is down for a few seconds while it does.':
      'ノード間の移動には yamabiko の再起動が必要です。その間、数秒間トンネルが切断されます。',
  'yamabiko moves between nodes when it starts. This records {name} as the node to start on; restart yamabiko to move.':
      'yamabiko がノードを移動するのは起動時です。{name} を起動時のノードとして記録します。移動するには yamabiko を再起動してください。',
  'Cancel': 'キャンセル',
  'Restart on {name}': '{name} で再起動',
  'Record': '記録',
  'could not move: {error}': '移動できませんでした: {error}',
  'Tracks': '番線',
  'Lanes': '支線',
  'Closed: {exit} has not answered': '運休中: {exit} から応答がありません',
  'At {on} until {exit} answers': '{exit} の応答まで {on} を経由',
  'Lane {lane} is now at {name}.': '支線 {lane} は {name} 経由になりました。',
  'Lanes, one "name = node" per line: a rule that ends in the name of a lane goes by its node':
      '支線 (1 行に 1 つ、"名前 = ノード" の形式)。支線の名前で終わるルールはそのノードを経由します',
  '"{line}" is not a lane: write name = node':
      '"{line}" は支線として読めません。名前 = ノード の形式で書いてください',
  '{n} of {all} in service': '運行中 {n} / {all}',
  'Out of service': '使用停止',
  'Being measured': '測定中',
  'Standby': '待機',
  '{pct} % lost': '損失 {pct} %',
  'Line': '回線',
  'Traffic': 'トラフィック',
  'to {rate}': '最大 {rate}',
  'last 2 minutes': '直近 2 分間',
  'Down': '下り',
  'Up': '上り',
  '{amount} in all': '累計 {amount}',
  'Round trip': '往復時間',
  'shortest {ms} ms': '最短 {ms} ms',
  'not measured on this session': 'このセッションでは未測定',
  'Capacity': '推定帯域',
  'Lost inbound': '受信損失',
  'Repaired': '修復',
  'of {n}': '/ {n}',
  'Sizes dropped': '破棄されるサイズ',
  'none': 'なし',
  'Largest datagram': '最大データグラム',
  'Route': '経路',
  'here': 'この端末',
  'hop {n}': 'ホップ {n}',

  // The apps page.
  'Routing by application': 'アプリ別ルーティング',
  'Add app': 'アプリを追加',
  'Add application': 'アプリを追加',
  'executable, e.g. cs2.exe': '実行ファイル名 (例: cs2.exe)',
  'Add': '追加',
  'Drag apps between columns. Direct = bypass tunnel · Smart = overseas DNS + tunnel · Proxy = fully tunnelled.':
      'アプリを列の間でドラッグします。直結 = トンネルを経由しない · スマート = 海外 DNS + トンネル · プロキシ = すべてトンネル経由。',
  'Per-app routing ON': 'アプリ別ルーティング: オン',
  'Per-app routing OFF': 'アプリ別ルーティング: オフ',
  'Smart DNS': 'スマート DNS',
  'Smart apps resolve via this overseas resolver (foreign IPs). Direct apps bypass the tunnel, straight out the physical NIC.':
      'スマートのアプリはこの海外リゾルバーで名前を解決します (海外の IP)。直結のアプリはトンネルを経由せず、物理 NIC から直接出ます。',
  'Direct': '直結',
  'bypass tunnel': 'トンネルを経由しない',
  'Smart': 'スマート',
  'overseas DNS + tunnel': '海外 DNS + トンネル',
  'Proxy': 'プロキシ',
  'fully tunnelled': 'すべてトンネル経由',
  'drop apps here': 'ここにアプリをドロップ',

  // The names page.
  'Tunnel': 'トンネル',
  'Blocked': 'ブロック',
  'As its address': 'アドレスに従う',
  'served from China, by a probe': '中国国内から配信 (プローブで判定)',
  'served from abroad, by a probe': '国外から配信 (プローブで判定)',
  'served from China, as the rest of its site': '中国国内から配信 (同じサイトに合わせて)',
  'served from abroad, as the rest of its site': '国外から配信 (同じサイトに合わせて)',
  'no rule names it': '該当する規則なし',
  'rule {rule}': '規則 {rule}',
  'the rules could not be read: {error}': '規則を読み込めませんでした: {error}',
  '{name}: no rule names it, and it has not been probed yet. It is sorted the first time it is asked.':
      '{name}: 該当する規則がなく、まだプローブもされていません。最初に問い合わせがあったときに振り分けられます。',
  'Saved. The rules are in effect.': '保存しました。規則は適用されています。',
  'Names are not sorted': 'ドメイン名は振り分けられていません',
  'Every name goes the way its address goes. The names desk is off, or yamabiko runs as a local proxy, where there is none.':
      'どのドメイン名も、そのアドレスと同じ経路を通ります。ドメイン名の振り分けがオフになっているか、振り分けのないローカルプロキシとして yamabiko が動作しています。',
  'Turn it on (takes a restart)': 'オンにする (再起動が必要)',
  'no contact': '応答なし',
  'sorted at the DNS question': 'DNS の問い合わせで振り分け',
  'questions': '件',
  '{n} sorted by a probe': 'うちプローブで判定 {n} 件',
  '{n} IPv6 questions answered empty': 'IPv6 の問い合わせ {n} 件に空の応答',
  'Probes': 'プローブ',
  '{n} names went as their site · {checked} answers checked, {corrected} put right':
      'サイトに合わせて振り分け {n} 件 · 応答の再確認 {checked} 件、訂正 {corrected} 件',
  '{n} names went as their site': 'サイトに合わせて振り分け {n} 件',
  'Routes made': '作成したルート',
  '{out} out, {in} in, {failed} failed': 'トンネル外 {out}、トンネル内 {in}、失敗 {failed}',
  '{out} out, {in} in': 'トンネル外 {out}、トンネル内 {in}',
  'Which way would a name go?': 'ドメイン名の行き先を調べる',
  'Ask': '調べる',
  'Rules': '規則',
  'Sort names no rule names': '規則にない名前も振り分ける',
  'The most specific rule wins, in whatever order they stand: a name, then the longest suffix, then a keyword. A list is a file of names beside yamabiko.toml.':
      '並び順に関係なく、最も具体的な規則が優先されます。名前の完全一致、最長のサフィックス、キーワードの順です。リストは yamabiko.toml と同じフォルダーにあるドメイン名のファイルです。',
  'Keep what probes found across restarts, encrypted for this user alone. Turned off, what was kept is deleted.':
      'プローブの結果を再起動後も保持します (このユーザーだけが読めるよう暗号化)。オフにすると、保持していた結果は削除されます。',
  'Add a rule': '規則を追加',
  'Save rules': '規則を保存',
  'Remove': '削除',
  'Lately': '最近',
  '{n} names': '{n} 件',
  'No name asked yet.': 'まだ問い合わせはありません。',
  'a route into the tunnel': 'トンネル内へのルート',
  'a route out of the tunnel': 'トンネル外へのルート',

  // The connections page.
  '{n} open': '{n} 件',
  '{shown} of {n} open': '{n} 件中 {shown} 件',
  'Program or address': 'プログラムまたはアドレス',
  'no attributable connections': 'プログラムを特定できる接続はありません',
  'none of them has that in it': '一致する接続はありません',

  // The log page.
  '1 line': '1 行',
  '{n} lines': '{n} 行',
  '{shown} of {n} lines': '{n} 行中 {shown} 行',
  'Find in the log': 'ログを検索',
  'Follow': '自動スクロール',
  'Copy what is shown': '表示中の行をコピー',
  'yamabiko does not answer': 'yamabiko が応答しません',
  'nothing logged yet': 'まだログはありません',
  'no line has that in it': '一致する行はありません',

  // The devices page.
  'Devices': 'デバイス',
  'no SOCKS5 entry': 'SOCKS5 入口なし',
  'SOCKS5 entry at {address}': 'SOCKS5 入口: {address}',
  'Phones, televisions and other machines on this network can use the tunnel through this one, by its SOCKS5 entry. With no keys, any device on the network may. Once there is a key, every device but this machine has to give one.':
      '同じネットワークにあるスマートフォンやテレビなどの機器は、このマシンの SOCKS5 入口を通してトンネルを利用できます。キーがない間は、ネットワーク上のどの機器でも利用できます。キーを 1 つでも作成すると、このマシン以外のすべての機器にキーが必要になります。',
  'This yamabiko runs as a network adapter and has no SOCKS5 entry, so there is nothing for a device to connect to. A machine that shares its tunnel runs with socks-listen (for example 0.0.0.0:1080) in place of tun-addr.':
      'この yamabiko はネットワーク アダプターとして動作しており、SOCKS5 入口がないため、ほかの機器の接続先がありません。トンネルを共有するマシンでは、tun-addr の代わりに socks-listen (例: 0.0.0.0:1080) を設定して実行します。',
  'The entry listens at {address}, which only this machine reaches. For other devices, set socks-listen to an address the network reaches, for example 0.0.0.0:1080, and restart.':
      '入口は {address} で待ち受けており、このマシンからしか到達できません。ほかの機器から使うには、socks-listen をネットワークから到達できるアドレス (例: 0.0.0.0:1080) に設定して再起動してください。',
  'A key for a device': '機器用のキー',
  'phone, tv, laptop …': 'phone、tv、laptop …',
  'Make a key': 'キーを作成',
  'A name is letters, digits, - and _: the device the key is for, such as phone or tv.':
      '名前に使えるのは英数字と - と _ です。phone や tv のように、キーを使う機器の名前を付けます。',
  'A key for {name} is made, and in effect.': '{name} のキーを作成しました。すでに有効です。',
  'The first key closes the entry to every device that has none.':
      '最初のキーを作成すると、キーのない機器はすべて入口を使えなくなります。',
  'One key for each device: revoking it shuts out that device alone.':
      'キーは機器ごとに 1 つです。失効させると、その機器だけが使えなくなります。',
  'Keys': 'キー',
  '{n} devices': '{n} 台',
  'No keys yet.': 'キーはまだありません。',
  'Revoke': '失効',
  'Revoke the key of {name}?': '{name} のキーを失効させますか?',
  'This is the last key. With no keys, any device on this network may use the entry without one.':
      'これが最後のキーです。キーがなくなると、このネットワーク上のどの機器もキーなしで入口を使えるようになります。',
  'The device is shut out within seconds. The other keys stay as they are.':
      'この機器は数秒以内に使えなくなります。ほかのキーはそのままです。',
  'The key of {name} is revoked.': '{name} のキーを失効させました。',
  'There is no address to give this device yet: the entry is not one other devices reach, or this machine is on no private network now.':
      'この機器に伝えるアドレスがまだありません。入口にほかの機器から到達できないか、このマシンが現在プライベート ネットワークに接続していません。',
  'QR code': 'QR コード',
  'no code': 'コードなし',
  'Server': 'サーバー',
  'Port': 'ポート',
  'User name': 'ユーザー名',
  'Password': 'パスワード',
  'Copy the link': 'リンクをコピー',
  'Copy the key': 'キーをコピー',
  'The link is copied.': 'リンクをコピーしました。',
  'The key is copied.': 'キーをコピーしました。',
  'Cover the key': 'キーを隠す',
  'Scan the code with the device, or type these into its proxy settings. The key is the password.':
      '機器でコードを読み取るか、機器のプロキシ設定にこれらを入力します。キーがパスワードです。',
  // The settings page.
  'Form': 'フォーム',
  'Raw TOML': 'TOML を直接編集',
  'Subscription': 'サブスクリプション',
  'Test': 'テスト',
  'Reload': '再読み込み',
  'Save': '保存',
  'saved': '保存しました',
  'load failed: {error}': '読み込みに失敗しました: {error}',
  '{key} must be an integer': '{key} は整数で指定してください',
  'Retry loading config': '設定を再読み込み',
  'Address': 'アドレス',
  'https://… a list of tsubasa:// nodes': 'https://… (tsubasa:// ノードの一覧)',
  '1 node from it, last fetched {when}': 'ここからのノード 1 件、最終取得 {when}',
  '{n} nodes from it, last fetched {when}': 'ここからのノード {n} 件、最終取得 {when}',
  'never': 'なし',
  'Fetching replaces the nodes this subscription gave before with the ones it gives now. Nodes added by hand stay.':
      '取得すると、このサブスクリプションから以前に追加されたノードが最新のものに置き換わります。手動で追加したノードはそのまま残ります。',
  'Fetch': '取得',
  'Update': '更新',
  'fetching the subscription…': 'サブスクリプションを取得しています…',
  'fetched': '取得しました',
  'the subscription could not be fetched: {error}':
      'サブスクリプションを取得できませんでした: {error}',
  'testing nodes…': 'ノードをテストしています…',
  'no nodes configured': 'ノードが設定されていません',
  'node test failed: {error}': 'ノードのテストに失敗しました: {error}',
  'Exits and routing': '出口とルーティング',
  'Exits (one "name=host:port" per line)': '出口 (1 行に 1 つ、"name=host:port" の形式)',
  'Nodes (one tsubasa:// URI per line — from the subscription, or hand-added)':
      'ノード (1 行に 1 つの tsubasa:// URI。サブスクリプションから、または手動で追加)',
  'Active exit': '使用する出口',
  'name of the startup exit': '起動時に使う出口の名前',
  'Keep China direct': '中国向けは直結',
  'China IPs bypass the tunnel (embedded chnroute)':
      '中国の IP はトンネルを経由しません (内蔵の chnroute)',
  'Extra direct CIDRs (one per line)': '追加の直結 CIDR (1 行に 1 つ)',
  'Route rules, one per line (cidr,8.8.8.0/24,direct · suffix,example.com,direct; names are edited on the Names page too)':
      'ルート規則 (1 行に 1 つ。cidr,8.8.8.0/24,direct · suffix,example.com,direct。ドメイン名の規則は「ドメイン」ページでも編集できます)',
  'Interface': 'インターフェイス',
  'TUN address': 'TUN アドレス',
  'TUN name': 'TUN 名',
  'Wire MTU': '回線 MTU',
  'Transport': 'トランスポート',
  'Wire transport': 'トランスポート方式',
  'blank = plain TCP': '空欄 = 平文 TCP',
  'SOCKS listen': 'SOCKS 待ち受け',
  'blank = TUN mode': '空欄 = TUN モード',
  'TCP insecure TLS': '安全でない TLS (TCP)',
  'skip certificate verification for self-signed stream exits':
      '自己署名のストリーム出口で証明書の検証を省略',
  'Drop window': '破棄サイズ範囲',
  'Reshape policy': '整形ポリシー',
  'Self-calibrate': '自動較正',
  'discover + track the drop window': '破棄サイズ範囲を検出して追跡',
  'PMTU discovery': 'PMTU 探索',
  'find the largest non-fragmenting size': '断片化しない最大サイズを探す',
  'Reorder buffer': '並べ替えバッファー',
  'resequence tunnel DATA before the inner TCP sees it':
      '内側の TCP に渡す前にトンネルの DATA を並べ直す',
  'Paths': '経路数',
  '1 = one socket; 4 = four source ports, best ones used':
      '1 = ソケット 1 つ、4 = 送信元ポート 4 つ (良いものを使用)',
  'Error correction': '誤り訂正',
  'Forward error correction': '前方誤り訂正 (FEC)',
  'recover loss without retransmits (set on both ends)': '再送せずに損失を回復 (両端で設定)',
  'Sources / generation': '世代あたりのソース数',
  'Baseline repairs': '基本の修復パケット数',
  'Congestion control': '輻輳制御',
  'Copa pacing': 'Copa ペーシング',
  'delay-based, loss-insensitive (both ends)': '遅延ベースで損失に左右されない (両端)',
  'Competitive mode': '競合モード',
  'hold share vs buffer-fillers': 'バッファーを埋めるフローに対して帯域を確保',
  'Obfuscation': '難読化',
  'PSK-keyed wire (set on both ends)': 'PSK を鍵にした通信 (両端で設定)',
  'Obfuscation prefix': '難読化プレフィックス',
  'Tuning and endpoints': 'チューニングとエンドポイント',
  'Autotune interval': '自動チューニング間隔',
  'e.g. 30m (blank = off)': '例: 30m (空欄 = オフ)',
  'Keepalive': 'キープアライブ',
  'e.g. 15s': '例: 15s',
  'Scorecard interval': 'スコアカード間隔',
  'e.g. 1h (blank = off)': '例: 1h (空欄 = オフ)',
  'Control endpoint': '制御エンドポイント',
  'Metrics endpoint': 'メトリクス エンドポイント',
  'blank = off': '空欄 = オフ',
};

/// The Chinese table (Simplified), key for key what the Japanese one has.
const Map<String, String> zh = {
  // The bar across the top, the tray and the look.
  'Service': '运行',
  'Apps': '应用',
  'Names': '域名',
  'Connections': '连接',
  'Log': '日志',
  'Settings': '设置',
  'In service': '运行中',
  'No contact': '无响应',
  'Stopping': '正在停止',
  'Starting': '正在启动',
  'Restart service': '重新启动',
  'Stop service': '停止运行',
  'Line colour': '线路颜色',
  'Night service': '夜间运行',
  'dark boards': '深色模式',
  'Language': '语言',
  'Close': '关闭',
  'Minimise': '最小化',
  'Maximise': '最大化',
  'Restore': '还原',
  'Show': '显示',
  'Run at startup': '开机启动',
  'Quit': '退出',
  'Saved. yamabiko takes its settings when it starts.':
      '已保存。设置在 yamabiko 启动时生效。',
  'Saved. Restart yamabiko for the settings to take effect.':
      '已保存。重新启动 yamabiko 后设置生效。',
  'Later': '稍后',
  'yamabiko was asked to stop and still answers': '已要求 yamabiko 停止，但它仍在响应',
  'yamabiko could not be stopped: {error}': '无法停止 yamabiko：{error}',
  'yamabiko could not be started: {error}': '无法启动 yamabiko：{error}',
  // The service page.
  'Service stopped': '已停止运行',
  'Service suspended': '运行中断',
  'yamabiko was stopped from this panel.': 'yamabiko 已从本面板停止。',
  'yamabiko does not answer at\n{address}': 'yamabiko 在以下地址没有响应：\n{address}',
  'Start service': '开始运行',
  'Try again': '重试',
  'Starting it asks for administrator rights when its configuration creates a network adapter.':
      '如果配置需要创建网络适配器，启动时会请求管理员权限。',
  'Start yamabiko with control = "127.0.0.1:9301" in its configuration. Put yamabiko and yamabiko.toml beside this panel and it can be started from here.':
      '请在配置中写上 control = "127.0.0.1:9301" 再启动 yamabiko。把 yamabiko 和 yamabiko.toml 放在本面板的同一文件夹里，就能从这里启动。',
  'Service status': '运行状况',
  'not checked yet': '尚未检查',
  'as of {time}': '截至 {time}',
  'Check': '检查',
  'in use': '使用中',
  'not checked': '未检查',
  'no answer': '无响应',
  '{detail} · restart': '{detail} · 需重启',
  'Changing to {name} …': '正在换乘到 {name}…',
  'This session is under its post-quantum keys (ML-KEM-768)':
      '本会话已受抗量子密钥 (ML-KEM-768) 保护',
  'Connections begun on {name} finish there; new ones go here.':
      '在 {name} 上开始的连接会在那边走完，新连接走这里。',
  '{name} · 1 connection finishing': '{name} · 1 个连接待完成',
  '{name} · {n} connections finishing': '{name} · {n} 个连接待完成',
  'Now at {name}, in {secs} s.': '已换乘到 {name}（{secs} 秒）。',
  'Now at {name}, in {secs} s. A connection under way finishes at {from}.':
      '已换乘到 {name}（{secs} 秒）。1 个进行中的连接将在 {from} 上走完。',
  'Now at {name}, in {secs} s. {n} connections under way finish at {from}.':
      '已换乘到 {name}（{secs} 秒）。{n} 个进行中的连接将在 {from} 上走完。',
  'Could not reach {name}: nothing changed.': '无法到达 {name}，没有任何改变。',
  'The move failed: {error}': '换乘失败：{error}',
  'Move to {name}': '换乘到 {name}',
  'yamabiko restarts to move between nodes. The tunnel is down for a few seconds while it does.':
      '在节点之间移动需要重新启动 yamabiko，期间隧道会中断几秒。',
  'yamabiko moves between nodes when it starts. This records {name} as the node to start on; restart yamabiko to move.':
      'yamabiko 在启动时才会更换节点。这里把 {name} 记为启动节点；重新启动 yamabiko 后生效。',
  'Cancel': '取消',
  'Restart on {name}': '在 {name} 上重新启动',
  'Record': '记录',
  'could not move: {error}': '无法移动：{error}',
  'Tracks': '股道',
  'Lanes': '分线',
  'Closed: {exit} has not answered': '停运：{exit} 没有应答',
  'At {on} until {exit} answers': '暂走 {on}，等待 {exit} 应答',
  'Lane {lane} is now at {name}.': '分线 {lane} 已改走 {name}。',
  'Lanes, one "name = node" per line: a rule that ends in the name of a lane goes by its node':
      '分线（每行一条，格式为 "名称 = 节点"）：以分线名结尾的规则走该节点',
  '"{line}" is not a lane: write name = node': '"{line}" 不是一条分线：请写成 名称 = 节点',
  '{n} of {all} in service': '{n} / {all} 运行中',
  'Out of service': '停用',
  'Being measured': '测量中',
  'Standby': '备用',
  '{pct} % lost': '丢包 {pct} %',
  'Line': '线路',
  'Traffic': '流量',
  'to {rate}': '最高 {rate}',
  'last 2 minutes': '最近 2 分钟',
  'Down': '下行',
  'Up': '上行',
  '{amount} in all': '累计 {amount}',
  'Round trip': '往返时间',
  'shortest {ms} ms': '最短 {ms} ms',
  'not measured on this session': '本会话尚未测量',
  'Capacity': '估计带宽',
  'Lost inbound': '入站丢包',
  'Repaired': '已修复',
  'of {n}': '/ {n}',
  'Sizes dropped': '被丢弃的包长',
  'none': '无',
  'Largest datagram': '最大数据报',
  'Route': '路径',
  'here': '本机',
  'hop {n}': '第 {n} 跳',
  // The apps page.
  'Routing by application': '按应用分流',
  'Add app': '添加应用',
  'Add application': '添加应用',
  'executable, e.g. cs2.exe': '可执行文件名，例如 cs2.exe',
  'Add': '添加',
  'Drag apps between columns. Direct = bypass tunnel · Smart = overseas DNS + tunnel · Proxy = fully tunnelled.':
      '在各列之间拖动应用。直连 = 不经隧道 · 智能 = 境外 DNS + 隧道 · 代理 = 全部走隧道。',
  'Per-app routing ON': '按应用分流：开',
  'Per-app routing OFF': '按应用分流：关',
  'Smart DNS': '智能 DNS',
  'Smart apps resolve via this overseas resolver (foreign IPs). Direct apps bypass the tunnel, straight out the physical NIC.':
      '“智能”应用通过这个境外解析器解析域名（得到境外 IP）。“直连”应用不经隧道，直接从物理网卡出去。',
  'Direct': '直连',
  'bypass tunnel': '不经隧道',
  'Smart': '智能',
  'overseas DNS + tunnel': '境外 DNS + 隧道',
  'Proxy': '代理',
  'fully tunnelled': '全部走隧道',
  'drop apps here': '把应用拖到这里',
  // The names page.
  'Tunnel': '隧道',
  'Blocked': '已拦截',
  'As its address': '按地址',
  'served from China, by a probe': '由境内提供（探测判定）',
  'served from abroad, by a probe': '由境外提供（探测判定）',
  'served from China, as the rest of its site': '由境内提供（与同站点一致）',
  'served from abroad, as the rest of its site': '由境外提供（与同站点一致）',
  'no rule names it': '没有匹配的规则',
  'rule {rule}': '规则 {rule}',
  'the rules could not be read: {error}': '无法读取规则：{error}',
  '{name}: no rule names it, and it has not been probed yet. It is sorted the first time it is asked.':
      '{name}：没有匹配的规则，也还没有探测过。首次查询时会被分流。',
  'Saved. The rules are in effect.': '已保存。规则已生效。',
  'Names are not sorted': '域名未分流',
  'Every name goes the way its address goes. The names desk is off, or yamabiko runs as a local proxy, where there is none.':
      '每个域名都按其地址的去向走。域名分流已关闭，或者 yamabiko 以本地代理方式运行（该方式下没有域名分流）。',
  'Turn it on (takes a restart)': '开启（需重启）',
  'no contact': '无响应',
  'sorted at the DNS question': '在 DNS 查询时分流',
  'questions': '次查询',
  '{n} sorted by a probe': '其中 {n} 次由探测判定',
  '{n} IPv6 questions answered empty': '{n} 次 IPv6 查询返回空应答',
  'Probes': '探测',
  '{n} names went as their site · {checked} answers checked, {corrected} put right':
      '{n} 个域名随站点分流 · 复查应答 {checked} 次，纠正 {corrected} 次',
  '{n} names went as their site': '{n} 个域名随站点分流',
  'Routes made': '已建路由',
  '{out} out, {in} in, {failed} failed': '隧道外 {out}，隧道内 {in}，失败 {failed}',
  '{out} out, {in} in': '隧道外 {out}，隧道内 {in}',
  'Which way would a name go?': '查询域名的去向',
  'Ask': '查询',
  'Rules': '规则',
  'Sort names no rule names': '没有规则的域名也分流',
  'The most specific rule wins, in whatever order they stand: a name, then the longest suffix, then a keyword. A list is a file of names beside yamabiko.toml.':
      '不论排列顺序，最具体的规则优先：先是完整域名，然后是最长的后缀，最后是关键字。列表是放在 yamabiko.toml 旁边的域名文件。',
  'Keep what probes found across restarts, encrypted for this user alone. Turned off, what was kept is deleted.':
      '重启后保留探测结果（加密保存，仅当前用户可读）。关闭后，已保留的结果会被删除。',
  'Add a rule': '添加规则',
  'Save rules': '保存规则',
  'Remove': '删除',
  'Lately': '最近',
  '{n} names': '{n} 个域名',
  'No name asked yet.': '还没有查询。',
  'a route into the tunnel': '进隧道的路由',
  'a route out of the tunnel': '出隧道的路由',
  // The connections page.
  '{n} open': '{n} 个',
  '{shown} of {n} open': '{n} 个中的 {shown} 个',
  'Program or address': '程序或地址',
  'no attributable connections': '没有能确定所属程序的连接',
  'none of them has that in it': '没有匹配的连接',
  // The log page.
  '1 line': '1 行',
  '{n} lines': '{n} 行',
  '{shown} of {n} lines': '{n} 行中的 {shown} 行',
  'Find in the log': '在日志中查找',
  'Follow': '自动滚动',
  'Copy what is shown': '复制当前显示的行',
  'yamabiko does not answer': 'yamabiko 没有响应',
  'nothing logged yet': '还没有日志',
  'no line has that in it': '没有匹配的行',
  // The devices page.
  'Devices': '设备',
  'no SOCKS5 entry': '没有 SOCKS5 入口',
  'SOCKS5 entry at {address}': 'SOCKS5 入口：{address}',
  'Phones, televisions and other machines on this network can use the tunnel through this one, by its SOCKS5 entry. With no keys, any device on the network may. Once there is a key, every device but this machine has to give one.':
      '同一网络里的手机、电视等设备，可以通过本机的 SOCKS5 入口使用隧道。没有密钥时，网络里的任何设备都能用。只要建了一个密钥，除本机以外的所有设备都必须提供密钥。',
  'This yamabiko runs as a network adapter and has no SOCKS5 entry, so there is nothing for a device to connect to. A machine that shares its tunnel runs with socks-listen (for example 0.0.0.0:1080) in place of tun-addr.':
      '当前 yamabiko 以网络适配器方式运行，没有 SOCKS5 入口，其他设备无处可连。要共享隧道的机器，请用 socks-listen（例如 0.0.0.0:1080）代替 tun-addr 来运行。',
  'The entry listens at {address}, which only this machine reaches. For other devices, set socks-listen to an address the network reaches, for example 0.0.0.0:1080, and restart.':
      '入口监听在 {address}，只有本机能访问。要让其他设备使用，请把 socks-listen 设为网络可达的地址（例如 0.0.0.0:1080）并重新启动。',
  'A key for a device': '设备密钥',
  'phone, tv, laptop …': 'phone、tv、laptop …',
  'Make a key': '生成密钥',
  'A name is letters, digits, - and _: the device the key is for, such as phone or tv.':
      '名称只能用字母、数字、- 和 _，写上使用这个密钥的设备，例如 phone 或 tv。',
  'A key for {name} is made, and in effect.': '已为 {name} 生成密钥，并已生效。',
  'The first key closes the entry to every device that has none.':
      '生成第一个密钥后，没有密钥的设备都将无法使用入口。',
  'One key for each device: revoking it shuts out that device alone.':
      '每台设备一个密钥：吊销后只有那台设备不能再用。',
  'Keys': '密钥',
  '{n} devices': '{n} 台',
  'No keys yet.': '还没有密钥。',
  'Revoke': '吊销',
  'Revoke the key of {name}?': '吊销 {name} 的密钥？',
  'This is the last key. With no keys, any device on this network may use the entry without one.':
      '这是最后一个密钥。没有密钥后，本网络里的任何设备都能不带密钥使用入口。',
  'The device is shut out within seconds. The other keys stay as they are.':
      '这台设备会在几秒内无法使用。其他密钥不受影响。',
  'The key of {name} is revoked.': '已吊销 {name} 的密钥。',
  'There is no address to give this device yet: the entry is not one other devices reach, or this machine is on no private network now.':
      '还没有可以告诉这台设备的地址：入口不是其他设备能访问到的，或者本机当前不在任何私有网络里。',
  'QR code': '二维码',
  'no code': '无二维码',
  'Server': '服务器',
  'Port': '端口',
  'User name': '用户名',
  'Password': '密码',
  'Copy the link': '复制链接',
  'Copy the key': '复制密钥',
  'The link is copied.': '已复制链接。',
  'The key is copied.': '已复制密钥。',
  'Cover the key': '隐藏密钥',
  'Scan the code with the device, or type these into its proxy settings. The key is the password.':
      '用设备扫描二维码，或把这些填进设备的代理设置。密钥就是密码。',
  // The settings page.
  'Quick setup': '快速配置',
  'Paste a tsubasa:// share link for each server. The password, transport and obfuscation settings are carried by the link.':
      '每个服务器粘贴一个 tsubasa:// 分享链接。密码、传输方式和混淆设置都包含在链接里。',
  'No server nodes yet. Add a share link or import a subscription.':
      '还没有服务器节点。请添加分享链接或导入订阅。',
  'Add share link': '添加分享链接',
  'Add from clipboard': '从剪贴板添加',
  'Clipboard has no text to add.': '剪贴板里没有可添加的文本。',
  'Could not read the clipboard.': '无法读取剪贴板。',
  'Import subscription': '导入订阅',
  'Add server node': '添加服务器节点',
  'Share link': '分享链接',
  'A node must start with tsubasa://': '节点必须以 tsubasa:// 开头',
  'Node added. Save to apply it.': '节点已添加，保存后生效。',
  'Advanced settings': '高级设置',
  'MTU, FEC, transport defaults and custom routes': 'MTU、FEC、传输默认值和自定义路由',
  'Routing mode': '路由模式',
  'How should traffic be routed?': '流量如何分流？',
  'Smart split (recommended)': '智能分流（推荐）',
  'Global proxy': '全局代理',
  'Custom rules': '自定义规则',
  'All IPv4 traffic uses the selected server. IPv6 remains blocked by default.':
      '所有 IPv4 流量走当前服务器，IPv6 默认保持拦截。',
  'Your advanced CIDR and domain rules are active.': '高级 CIDR 和域名规则正在生效。',
  'Mainland China IPs go direct; other IPv4 traffic uses the selected server.':
      '境内 IP 直连，其他 IPv4 流量走当前服务器。',
  'Legacy exits and custom routing': '旧版出口和自定义路由',
  'Legacy exits (one "name=host:port" per line)': '旧版出口（每行一个，格式为 "名称=主机:端口"）',
  'Node links (advanced text editor)': '节点链接（高级文本编辑）',
  'Active node': '当前节点',
  'node name': '节点名称',
  'Lanes (advanced)': '分线（高级）',
  'Extra direct CIDRs (one per line)': '额外直连 CIDR（每行一个）',
  'Route rules (advanced)': '路由规则（高级）',
  'Transport defaults': '传输默认设置',
  'Form': '表单',
  'Raw TOML': '直接编辑 TOML',
  'Subscription': '订阅',
  'Test': '测试',
  'Reload': '重新加载',
  'Save': '保存',
  'saved': '已保存',
  'load failed: {error}': '加载失败：{error}',
  '{key} must be an integer': '{key} 必须是整数',
  'Retry loading config': '重新加载配置',
  'Address': '地址',
  'https://… a list of tsubasa:// nodes': 'https://…（tsubasa:// 节点列表）',
  '1 node from it, last fetched {when}': '来自它的节点 1 个，上次获取 {when}',
  '{n} nodes from it, last fetched {when}': '来自它的节点 {n} 个，上次获取 {when}',
  'never': '从未',
  'Fetching replaces the nodes this subscription gave before with the ones it gives now. Nodes added by hand stay.':
      '获取后，这个订阅以前给出的节点会被替换成现在给出的。手动添加的节点保持不变。',
  'Fetch': '获取',
  'Update': '更新',
  'fetching the subscription…': '正在获取订阅…',
  'fetched': '已获取',
  'the subscription could not be fetched: {error}': '无法获取订阅：{error}',
  'testing nodes…': '正在测试节点…',
  'no nodes configured': '没有配置节点',
  'node test failed: {error}': '节点测试失败：{error}',
  'Exits and routing': '出口与路由',
  'Exits (one "name=host:port" per line)': '出口（每行一个，格式为 "name=host:port"）',
  'Nodes (one tsubasa:// URI per line — from the subscription, or hand-added)':
      '节点（每行一个 tsubasa:// URI，来自订阅或手动添加）',
  'Active exit': '使用的出口',
  'name of the startup exit': '启动时使用的出口名称',
  'Keep China direct': '境内直连',
  'China IPs bypass the tunnel (embedded chnroute)': '境内 IP 不经隧道（内置 chnroute）',
  'Extra direct CIDRs (one per line)': '额外直连的 CIDR（每行一个）',
  'Route rules, one per line (cidr,8.8.8.0/24,direct · suffix,example.com,direct; names are edited on the Names page too)':
      '路由规则，每行一条（cidr,8.8.8.0/24,direct · suffix,example.com,direct；域名规则也可以在“域名”页编辑）',
  'Interface': '接口',
  'TUN address': 'TUN 地址',
  'TUN name': 'TUN 名称',
  'Wire MTU': '线路 MTU',
  'Transport': '传输',
  'Wire transport': '传输方式',
  'blank = plain TCP': '留空 = 明文 TCP',
  'SOCKS listen': 'SOCKS 监听',
  'blank = TUN mode': '留空 = TUN 模式',
  'TCP insecure TLS': '不安全的 TLS（TCP）',
  'skip certificate verification for self-signed stream exits':
      '对自签名的流式出口跳过证书验证',
  'Drop window': '丢弃包长范围',
  'Reshape policy': '整形策略',
  'Self-calibrate': '自动校准',
  'discover + track the drop window': '探测并跟踪丢弃包长范围',
  'PMTU discovery': 'PMTU 探测',
  'find the largest non-fragmenting size': '找出不分片的最大包长',
  'Reorder buffer': '重排缓冲',
  'resequence tunnel DATA before the inner TCP sees it':
      '在交给内层 TCP 之前把隧道的 DATA 重新排序',
  'Paths': '路径数',
  '1 = one socket; 4 = four source ports, best ones used':
      '1 = 一个套接字；4 = 四个源端口，使用其中好的',
  'Error correction': '纠错',
  'Forward error correction': '前向纠错 (FEC)',
  'recover loss without retransmits (set on both ends)': '不重传即可恢复丢包（两端都要设置）',
  'Sources / generation': '每代源包数',
  'Baseline repairs': '基础修复包数',
  'Congestion control': '拥塞控制',
  'Copa pacing': 'Copa 发送节奏',
  'delay-based, loss-insensitive (both ends)': '基于时延，不受丢包影响（两端）',
  'Competitive mode': '竞争模式',
  'hold share vs buffer-fillers': '面对占满缓冲的流量时保住带宽份额',
  'Obfuscation': '混淆',
  'PSK-keyed wire (set on both ends)': '以 PSK 为密钥的线路（两端都要设置）',
  'Obfuscation prefix': '混淆前缀',
  'Tuning and endpoints': '调优与端点',
  'Autotune interval': '自动调优间隔',
  'e.g. 30m (blank = off)': '例如 30m（留空 = 关）',
  'Keepalive': '保活',
  'e.g. 15s': '例如 15s',
  'Scorecard interval': '评分报告间隔',
  'e.g. 1h (blank = off)': '例如 1h（留空 = 关）',
  'Control endpoint': '控制端点',
  'Metrics endpoint': '指标端点',
  'blank = off': '留空 = 关',
};
