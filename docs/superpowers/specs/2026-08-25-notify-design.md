# ループの節目を macOS に通知する（loop-notify）設計

2026-08-25

## 解こうとしている問題

ループは 2 時間おきに黙って回る。人間がそれを知る手段は `/loop-status` を
叩くか `loops/STATE.md` を開くかで、**どちらも人間から見に行く必要がある**。

これが実害を出した。参考実装（akashic-recorder）で、Verifier が PR の本物の
欠陥を見つけて request-changes 相当の判定を出したのに、**11 日間放置された**。
その間ループは 63 回発火して 1 件も dispatch していない。人間は「たぶん回って
いるだろう」と思っていた。

さらに悪いことに、単一アカウント運用では GitHub がセルフレビューを拒むため、
approve 相当も request-changes も**人間から見える結果は同じ `needs-human`
ラベル**になる。ラベルだけでは合否が区別できず、判定の中身は
`loops/runs/*-verifier-*.md` を開かないと分からない。実際この PR は欠陥のまま
merge された。

**押し出し（push）の経路が 1 本も無い**、というのがこのハーネスの穴だった。

## 決定

macOS の通知センターに、ループの節目を push する。opt-in。

## 決定 1: 信号源は loops/STATE.md の "## Budget" 節にする

候補は 3 つあった。

| 候補 | 却下/採用の理由 |
|---|---|
| `loops/runs/*-verifier-pr-N.md` の出現 | **使えない。** `agent-run --log` は非追記の tee なので、このファイルは Verifier の**開始時**に作られて書き足されていく。「ファイルができた = 終わった」にならない |
| `loops/events.jsonl` | 機械可読で筋が良いが、**Verifier の完了を表す kind が無い**。tick 単位（`dispatch` / `finish`）しか記録していない |
| `loops/STATE.md` の `## Budget` 節 | **採用。** `record_state` が dispatch の最後にだけ追記する。maker / verifier / fixer / gate / 自動 merge の節目がすべてここを通るので、見張る場所が 1 つで足りる |

追記専用の節なので「行数が増えたか」だけで新着を判定できる。位置は
`loops/.notify-seen` に行数で持つ（gitignore 済み）。

**将来の改善（未実装）:** `events.mjs` の KINDS に `verify` を足し、
`dispatch-verifier` が判定を構造化して記録すれば、消費側が散文を読まずに済む。
判定の読み取りが 1 か所に集まる利点も大きい。今回は firing / dispatch-* に
一切手を入れずに済む形を優先した。

## 決定 2: ホスト側の LaunchAgent が実行する

ループは Docker コンテナの中で動くが、**コンテナからは macOS の通知を出せない**
（`osascript` も `terminal-notifier` もホストにしかなく、通知センターはホストの
GUI セッションに属する）。リポジトリはバインドマウントされているので、
`.loop/bin/loop-notify` 自身もコンテナが書いたログもホストから同じパスで見える。

`plist` は `WatchPaths`（STATE.md）と `StartInterval` の両方を持つ。
**片方では足りない。** WatchPaths だけだと、コンテナ内の書き込みがホストの
FSEvents に必ず伝わる保証がない（Docker Desktop のファイル共有実装に依存する）。
StartInterval だけだと最大で間隔ぶん遅れる。両方使って、速さと確実さを分ける。

## 決定 3: 有効/無効のスイッチを config に置かない

`[notify] enabled = true` を作らない。有効化の操作は「LaunchAgent を登録する」
そのもの（`--install`）で、状態は `--status` が答える。

スイッチを 2 つ持つと「`enabled = true` なのに通知が来ない（未登録）」という
食い違いが必ず起き、しかもそれは**静かに**起きる。このハーネスで最悪の
壊れ方は「設定は正しく見えるのに機能が黙って死んでいる」なので、真実を 1 つに
する（`gen-crontab` が壊れた設定値を既定に丸めて stderr に知らせるのと同じ方針）。

`loop-doctor` は登録状態を必ず 1 行出す。未登録は opt-in なので NG ではなく SKIP。

## 決定 4: 夜間は鳴らさず、持ち越す

ループは夜中も発火する。既定で `06:00-23:30` の間だけ通知する。

**窓の外では通知位置（`.notify-seen`）を進めない。** ここが要点で、進めてしまうと
夜間ぶんが永久に失われる。次に窓へ入った最初の実行が持ち越しをまとめて出す。
`active_from > active_until` と書けば日をまたぐ窓（22:00-02:00 など）になる。

持ち越しが `max_burst`（既定 5）を超えたら「N 件たまっています」の 1 通に
まとめる。朝いちで通知センターが埋まるのを防ぐため。

## 決定 5: 判定の読み取りはヒューリスティックだと認める

Verifier の判定は自由文で、書式が揃っていない。実例:

```
PR #11: **判定: approve 相当**
PR #13: ## 検証結果: request-changes
```

先頭 12 行を優先して見て、決まらなければ全文を見る。`request-changes` を
`approve` より先に判定する（否定的な判定を見落とす方が高くつくため）。

**取り違え得ることを前提にする。** 通知本文には検証ログの 1 行目をそのまま
載せ、人間が見出しと本文の食い違いに気づけるようにする。クリックすれば
該当 PR が開く。

## テスト

時刻（`LOOP_NOTIFY_NOW`）と通知先（`LOOP_NOTIFIER_BIN`）を環境変数で
差し替えられるようにした。実時刻に依存させると「23:35 に走らせたテストだけ
落ちる」が起きる。`.loop/tests/loop-notify.bats` に 13 件。

## 未解決

- **macOS 専用。** Linux ホストでは `--status` が SKIP を返して何もしない。
  `notify-send` への対応は要望が出てから
- 通知は「起きたこと」しか出さない。「10 日間 dispatch が 0 件」のような
  **起きていないこと**は検知できない。これは別の仕組み（sentinel）が要る
