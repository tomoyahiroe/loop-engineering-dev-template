#!/usr/bin/env bats

load helpers

# 通知先は stub に差し替える（実際に通知センターへ出さない）。
# stub は呼ばれるたびに 1 行を $CALLS に追記するので、件数と中身を検査できる。
setup() {
  TMP="$(mktemp -d)"
  REPO_ROOT="$TMP/repo"
  export REPO_ROOT
  mkdir -p "$REPO_ROOT/loops/runs"
  LOOP_DIR="$(make_loop_dir "$REPO_ROOT/.loop")"
  export LOOP_DIR

  CALLS="$TMP/calls"
  export CALLS
  cat > "$TMP/notifier-stub" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CALLS"
STUB
  chmod +x "$TMP/notifier-stub"
  LOOP_NOTIFIER_BIN="$TMP/notifier-stub"
  export LOOP_NOTIFIER_BIN

  # 窓の中を既定にする。窓を見るテストだけが個別に上書きする
  LOOP_NOTIFY_NOW="12:00"
  export LOOP_NOTIFY_NOW
}

teardown() { rm -rf "$TMP"; }

# STATE.md の "## Budget" 節に記録行を作る
state_with() {
  {
    printf '# STATE\n\n## Budget\n'
    for line in "$@"; do printf -- '- 2026-08-25: %s\n' "$line"; done
  } > "$REPO_ROOT/loops/STATE.md"
}

calls() { [ -f "$CALLS" ] && wc -l < "$CALLS" | tr -d ' ' || echo 0; }

@test "初回は通知せず、現在位置だけ記録する（過去ぶんが一気に飛ばない）" {
  state_with "verifier pr-1 ok" "verifier pr-2 ok" "verifier pr-3 ok"
  run "$LOOP_REAL_DIR/bin/loop-notify"
  [ "$status" -eq 0 ]
  [ "$(calls)" -eq 0 ]
  [ "$(cat "$REPO_ROOT/loops/.notify-seen")" -eq 3 ]
}

@test "2 回目以降は増えたぶんだけ通知する" {
  state_with "verifier pr-1 ok"
  "$LOOP_REAL_DIR/bin/loop-notify"
  state_with "verifier pr-1 ok" "verifier pr-2 ok"
  run "$LOOP_REAL_DIR/bin/loop-notify"
  [ "$status" -eq 0 ]
  [ "$(calls)" -eq 1 ]
  [[ "$(cat "$CALLS")" == *"PR #2 の検証が終わりました"* ]]
}

@test "増えていなければ何も出さない" {
  state_with "verifier pr-1 ok"
  "$LOOP_REAL_DIR/bin/loop-notify"
  run "$LOOP_REAL_DIR/bin/loop-notify"
  [ "$(calls)" -eq 0 ]
}

@test "窓の外では通知せず、位置も進めない（持ち越す）" {
  state_with "verifier pr-1 ok"
  "$LOOP_REAL_DIR/bin/loop-notify"
  state_with "verifier pr-1 ok" "maker issue-9 ok -> PR #20"

  LOOP_NOTIFY_NOW="01:00" run "$LOOP_REAL_DIR/bin/loop-notify"
  [ "$(calls)" -eq 0 ]
  # **位置が進んでいないことが要点。** 進めてしまうと夜間ぶんが永久に消える
  [ "$(cat "$REPO_ROOT/loops/.notify-seen")" -eq 1 ]

  # 窓に入った最初の実行で持ち越しが出る
  LOOP_NOTIFY_NOW="06:00" run "$LOOP_REAL_DIR/bin/loop-notify"
  [ "$(calls)" -eq 1 ]
  [[ "$(cat "$CALLS")" == *"PR #20"* ]]
  [ "$(cat "$REPO_ROOT/loops/.notify-seen")" -eq 2 ]
}

@test "窓の境界: active_until ちょうどは窓の外" {
  state_with "verifier pr-1 ok"
  "$LOOP_REAL_DIR/bin/loop-notify"
  state_with "verifier pr-1 ok" "verifier pr-2 ok"
  LOOP_NOTIFY_NOW="23:30" run "$LOOP_REAL_DIR/bin/loop-notify"
  [ "$(calls)" -eq 0 ]
  LOOP_NOTIFY_NOW="23:29" run "$LOOP_REAL_DIR/bin/loop-notify"
  [ "$(calls)" -eq 1 ]
}

@test "active_from > active_until なら日をまたぐ窓になる" {
  printf '[notify]\nactive_from = "22:00"\nactive_until = "02:00"\n' > "$LOOP_DIR/config.toml"
  state_with "verifier pr-1 ok"
  "$LOOP_REAL_DIR/bin/loop-notify"
  state_with "verifier pr-1 ok" "verifier pr-2 ok"

  LOOP_NOTIFY_NOW="12:00" run "$LOOP_REAL_DIR/bin/loop-notify"
  [ "$(calls)" -eq 0 ]
  LOOP_NOTIFY_NOW="23:00" run "$LOOP_REAL_DIR/bin/loop-notify"
  [ "$(calls)" -eq 1 ]
}

@test "壊れた時刻の設定は既定に丸め、通知が止まらない" {
  printf '[notify]\nactive_from = "26:99"\nactive_until = "ほげ"\n' > "$LOOP_DIR/config.toml"
  state_with "verifier pr-1 ok"
  "$LOOP_REAL_DIR/bin/loop-notify"
  state_with "verifier pr-1 ok" "verifier pr-2 ok"
  LOOP_NOTIFY_NOW="12:00" run "$LOOP_REAL_DIR/bin/loop-notify"
  [ "$(calls)" -eq 1 ]
}

@test "持ち越しが max_burst を超えたら 1 件にまとめる" {
  printf '[notify]\nmax_burst = 2\n' > "$LOOP_DIR/config.toml"
  state_with "verifier pr-1 ok"
  "$LOOP_REAL_DIR/bin/loop-notify"
  state_with "verifier pr-1 ok" "verifier pr-2 ok" "verifier pr-3 ok" "verifier pr-4 ok"
  run "$LOOP_REAL_DIR/bin/loop-notify"
  [ "$(calls)" -eq 1 ]
  [[ "$(cat "$CALLS")" == *"3 件たまっています"* ]]
  [ "$(cat "$REPO_ROOT/loops/.notify-seen")" -eq 4 ]
}

@test "検証ログから request-changes を読み取る" {
  state_with "verifier pr-1 ok"
  "$LOOP_REAL_DIR/bin/loop-notify"
  printf '## 検証結果: request-changes\n\n基準 5 が未充足。\n' \
    > "$REPO_ROOT/loops/runs/2026-08-25-verifier-pr-7.md"
  state_with "verifier pr-1 ok" \
             "verifier pr-7 ok (log: loops/runs/2026-08-25-verifier-pr-7.md)"
  run "$LOOP_REAL_DIR/bin/loop-notify"
  [[ "$(cat "$CALLS")" == *"修正要求"* ]]
  # 判定を取り違えても人間が気づけるよう、ログの 1 行目を本文に載せる
  [[ "$(cat "$CALLS")" == *"検証結果: request-changes"* ]]
}

@test "書式が違っても approve 相当を読み取る" {
  state_with "verifier pr-1 ok"
  "$LOOP_REAL_DIR/bin/loop-notify"
  printf '検証を完了しました。\n\n**判定: approve 相当**\n' \
    > "$REPO_ROOT/loops/runs/2026-08-25-verifier-pr-8.md"
  state_with "verifier pr-1 ok" \
             "verifier pr-8 ok (log: loops/runs/2026-08-25-verifier-pr-8.md)"
  run "$LOOP_REAL_DIR/bin/loop-notify"
  [[ "$(cat "$CALLS")" == *"approve 相当"* ]]
}

@test "PR が出ないまま終わった maker は警告として出す（worktree がコンテナ内に残る）" {
  state_with "verifier pr-1 ok"
  "$LOOP_REAL_DIR/bin/loop-notify"
  state_with "verifier pr-1 ok" "maker issue-7 完了したが PR なし (log: x.md)"
  run "$LOOP_REAL_DIR/bin/loop-notify"
  [[ "$(cat "$CALLS")" == *"Issue #7"* ]]
  [[ "$(cat "$CALLS")" == *"PR が出ていません"* ]]
}

@test "STATE.md が短くなったら通知せず位置を貼り直す（書き換えに追随する）" {
  state_with "a" "b" "c" "d"
  "$LOOP_REAL_DIR/bin/loop-notify"
  state_with "a"
  run "$LOOP_REAL_DIR/bin/loop-notify"
  [ "$(calls)" -eq 0 ]
  [ "$(cat "$REPO_ROOT/loops/.notify-seen")" -eq 1 ]
}

@test "--status は登録状態と時間帯を表示する" {
  run "$LOOP_REAL_DIR/bin/loop-notify" --status
  [ "$status" -eq 0 ]
  [[ "$output" == *"06:00-23:30"* ]]
}
