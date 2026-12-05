# autoship-action

[English](README.md) | 日本語

> この文書は [README.md](README.md) の日本語訳です。内容が食い違うときは、英語版が正です。

issue にラベルを付けると、Claude が最後まで進めます。実装し、pull request を開き、レビューに答え、失敗したテストを直し、
安全ならマージして、issue に報告します。すべて GitHub Actions の上で、
[anthropics/claude-code-action](https://github.com/anthropics/claude-code-action) を使って動きます。実装とレビューの経過は `claude[bot]` の名前で投稿されます。止まったときの知らせはワークフローのトークンで投稿されます（通常は `github-actions[bot]`）。

```
issue + ラベル "claude"
  └─ build    Claude が issue を実装し、pull request を開く
       └─ あなたのレビューのワークフロー（/code-review）とテストのワークフローが動く
            ├─ rerun    テストの失敗（1 回目） → そのワークフローの実行の失敗したジョブを 1 回だけ再実行する（Claude は動かない）
            └─ steward  ゲートが pull request を確かめ（Claude の外で）、そのあと Claude が
                          ok      → マージして issue に報告する
                          Important の指摘 / テストの再度の失敗 → 直して push する（4 コミットまで）。これを繰り返す
                          それ以外 → 止まって、issue であなたに知らせる（ラベル "needs-you"）
  └─ check    build か steward が終わらなかったとき（失敗・時間切れ・取り消し）だけ動き、issue であなたに知らせる
```

1 つのリポジトリで同時に進めるのは 1 件の issue だけです。Claude が issue を終えるか人に渡すと、ラベルの付いた次の issue を始めます。別ジョブの check が失敗を知らせた場合は、待っている issue の go ラベルを外して付け直すと、順番待ちが再開します。

## 何が何を決めるか

- **ゲート**（`bin/gate.sh`）は、pull request をマージしてよいかを、機械が確かめられる条件だけで決めます。
  リポジトリの `AGENTS.md` が自動マージを許している、決まりや権限を定めるファイル
  （`AGENTS.md`、`CLAUDE.md`、`REVIEW.md`、`.claude/`、`.github/workflows/`）に触れていない、報告されたチェックに失敗が無い、レビューが最新の
  コミットで動いた、Important の指摘が無い、の 5 つです。ゲートは Claude の外で動き、Claude が見るのは 1 行の結果だけです。
- **Claude** は、判断の要る部分を受け持ちます。実装すること、指摘が正しいかを決めること、テストが失敗した原因を
  見つけること、報告を書くことです。
- **check**（`bin/check.sh`）は、issue が黙って止まるのを防ぎます。Claude が終わったあと、何かが進んだか
  （build のあとなら pull request か質問。steward のあとならマージ、直しの push、あなたへの引き渡し）
  を確かめ、何も進んでいなければジョブを失敗にします。build か steward が終わらなかったときは、別のジョブが issue であなたに
  知らせます。これも Claude の外で動くので、Claude のトークンが切れていても働きます。
- **あなたのリポジトリ**は、テストの方法（`AGENTS.md`）、レビューで見ること（`REVIEW.md`）、ジョブを動かす場所を決めます。

autoship は GitHub Action です。版を固定して使ってください（`@v1`。もっとも厳密にするならコミットの SHA）。新しい版は
[releases](../../releases) に載ります。

## リポジトリの準備

1. リポジトリに [Claude GitHub App](https://github.com/apps/claude) を入れ、シークレット
   `CLAUDE_CODE_OAUTH_TOKEN` を登録します（`claude setup-token`）。
2. [`examples/autoship.yml`](examples/autoship.yml) と [`examples/review.yml`](examples/review.yml) を
   `.github/workflows/` に写し、`EDIT` と書かれた行（ランナー、ワークフローの名前）を直します。
   - Claude が動くジョブ（`build`、`steward`、レビュー）には、自前のランナーをおすすめします。ジョブが長くなることがあり、
     GitHub 提供のランナーの実行時間も使わないためです。`gh` が PATH にあることを確かめてください。
   - Claude が動かないジョブ（`rerun`、`check`）は、見本では `ubuntu-latest` で動きます。この 2 つは書き込みの権限
     （`rerun` は `actions: write`、`check` は issue と pull request）を持ちます。ジョブのあいだでファイルが残るランナーでは、
     Claude が残したものがその権限を使えてしまうためです。非公開のリポジトリでは GitHub 提供のランナーの実行時間を使います。
     どちらも短く、動くのはレビューかテストが失敗したとき（`rerun`）と、build か steward が終わらなかったとき（`check`）だけです。
   - GitHub 提供のランナーを使えない場合は、あなたのワークフローの `jobs.rerun.runs-on` と `jobs.check.runs-on` に、
     Claude のランナーと何も共有しないランナーを指定します。別のマシンか、ジョブごとに作り直される環境です。同じマシンの
     同じユーザーで動くランナーは、ラベルが違っても分離になりません。`rerun` のジョブは、自前のランナーで動くと必ず警告を
     出します。2 種類を見分けられないので、ジョブごとに作り直されるランナーなら、警告は無視してかまいません。
3. autoship が自分でマージしてよいなら、`AGENTS.md` に次の行を足します（無ければ、autoship はマージの前で止まってあなたに尋ねます）。
   ```
   - autoship-merge: allow
   ```
   テストの動かし方もそこに書きます。たとえば `.github/scripts/test.sh` です。
   マージの前に必ず走らせたいテストは、マージ先のブランチの保護ルールかルールセットで、そのチェックを必須にしてください。
   ゲートは、名前を指定したレビューが成功していることを求めます。ほかのチェックは、GitHub が報告した結果を見ます。起動しなかったテストのワークフローはチェックを残さないので、ゲートには見えません。
4. ラベル `claude`（go）と `needs-you`（人を待っている）を作ります。

check に見えないものがあります。ジョブが始まらない場合（ランナーが止まっている）、レビューのワークフローが動かない場合、
steward がどのワークフローも動かないコミット（`[skip ci]` の類の印つき）を push した直後に壊れた場合です。このとき autoship は
何も動いていません。ジョブにかかる時間を過ぎても autoship が静かなら、Actions のタブを見てください。

Claude のトークン（`claude[bot]`）は、内容が既定のブランチと一致するワークフローにしか発行されません。ワークフローの
ファイルをマージしてから試してください。

## 設定

`dzfl/autoship-action` の入力です（どのジョブでも `with:` で指定します）。

| 入力 | 既定 | 意味 |
|---|---|---|
| `job` | （必須） | `build`、`rerun`、`steward`、`check` のどれか |
| `claude_code_oauth_token` | （`build` と `steward` で必須） | Claude Code の OAuth トークン |
| `result` | なし | `check` だけ: build か steward のジョブの結果（`needs.<job>.result`） |
| `checked_head` | なし | `check` だけ: 見本のワークフローのとおり、steward のジョブの出力 `checked_head` を渡します。出力が無く、PR の先頭がきっかけのコミットと違うとき、check はコメントだけをします。出力が無く、PR がすでにマージされているか閉じられているときは、何も書きません（そのジョブはゲートの前で止まっています）。 |
| `model` | `opus` | Claude のモデル |
| `merge_marker` | `^(- )?autoship-merge: allow[[:space:]]*$` | 自動マージを許す `AGENTS.md` の行 |
| `review_check` | `claude-review` | レビューのジョブの名前 |
| `review_bot` | `claude[bot]` | レビューの指摘を投稿するアカウント |
| `label` | `claude` | go ラベル |
| `hold_label` | `needs-you` | 「人を待っている」を表すラベル |
| `notify` | リポジトリの所有者 | autoship が止まったときに宛名にする相手 |
| `related_token` | なし | `.github/related-repos` に書いたリポジトリを `~/repos/<name>` に取ってくるための読み取り用トークン |
| `github_token` | `github.token` | Claude の外で使うトークン（pull request を探す、ゲート、失敗したジョブの 1 回だけの再実行、check）。`actions: write` が要るのは `rerun` のジョブだけです。Claude の環境には、Claude が動くジョブのトークンが渡るので、再実行は別のジョブにしています |

Claude は、issue が書かれている言語で書きます。

## ファイル

| パス | 中身 |
|---|---|
| `action.yml` | アクション本体: ジョブを準備し、Claude を動かし、拒否されたツールの呼び出しを表示し、何かが進んだかを確かめる |
| `bin/prepare.sh` | ジョブの準備: ほかの pull request が進行中かを確かめ、ゲートを動かし、プロンプトと許可するツールを組み立てる |
| `bin/gate.sh` | ゲート |
| `bin/check.sh` | check: 何も残さなかったジョブを失敗にし、ジョブが終わらなかったときに人に知らせる |
| `bin/next.sh` | ラベルの付いた次の issue を始める |
| `bin/issue-footer.jq`, `bin/urlencode.sh` | スクリプトが共有する部品: pull request がどの issue のものか、URL に入れるラベル名 |
| `bin/denials.sh` | Claude に許可されなかったツールの呼び出しを表示する（アクションは既定で出力を隠すため） |
| `prompts/` | Claude への指示（build、steward） |
| `examples/` | 写して使うワークフローのファイル |
| `tests/` | テスト（`for t in tests/*.test.sh; do bash "$t"; done`） |

## ライセンス

MIT
