# luhmann-card-notes（卢曼卡片学习法）

按卢曼卡片笔记法（Zettelkasten）把想法记成原子卡片，并借助 [enquire-mcp](https://github.com/oomkapwn/enquire-mcp) 在笔记目录里找到相近卡片，经确认后建立双向链接。

## 为什么做这个

普通笔记工具最容易变成"收集箱"：写了很多，彼此不相连。卢曼卡片法的核心不是存，而是**连接**：

1. **一张卡片只写一个想法**，文件名就是一句能独立成立的陈述句
2. 记完立刻在已有卡片里找同主题的卡片，建立双向链接
3. 链接必须由用户确认，避免模型凭感觉乱连

这个 skill 把机械动作交给脚本（路径解析、主旨清洗、frontmatter、时间标签、备份、双向链接写入），把需要判断的部分留给 Agent 和用户（提炼一句话主旨、判断哪些检索结果真的相关、是否链接）。

## 架构

```
用户说"记录笔记"
        │
        ▼
  提炼一句话主旨（Agent，遵守卢曼命名规则）
        │
        ▼
┌──────────────────────────────────────────────┐
│ scripts/card_notes.sh write --title "<主旨>" │
│  stdin: 用户笔记原文                          │
│  · 读取共享 .env 的 NOTES_DIR                 │
│  · 清洗文件名、写 YAML frontmatter + created  │
│  · 生成 <NOTES_DIR>/<主旨>.md                 │
│  · stdout: JSON 回执（含 path/search_folder） │
└───────────────────┬──────────────────────────┘
                    │
                    ▼
┌──────────────────────────────────────────────┐
│ enquire-mcp obsidian_search                  │
│  folder = <NOTES_DIR 的 vault 相对路径>       │
│  按 score 取最高的 5 篇（排除新卡片）          │
│  没有可链接笔记 → 不返回候选                   │
└───────────────────┬──────────────────────────┘
                    │ 用户确认
                    ▼
┌──────────────────────────────────────────────┐
│ scripts/card_notes.sh link --from A --to B   │
│  · 两边各自追加 [[...]] 到 ## 相关链接         │
│  · 写入前备份，失败回滚，幂等                  │
└──────────────────────────────────────────────┘
```

## Quickstart

### 1. 安装依赖

写入和链接只需要 `bash` 与 `python3`（标准库）。相似度检索需要 [enquire-mcp](https://github.com/oomkapwn/enquire-mcp) 并把它配置为当前 vault 的 MCP server：

```bash
enquire-mcp serve --vault ~/Documents/Obsidian --persistent-index
```

写入由本 skill 的脚本完成，不依赖 `enquire-mcp` 的 `--enable-write`。

### 2. 初始化配置（一次，人工在终端跑）

```bash
bash scripts/card_notes.sh --detect          # 看本机有哪些 vault
bash scripts/card_notes.sh --init            # 写 ~/.mario-skills/.env
bash scripts/card_notes.sh --init --dry-run  # 先预览，不写盘
```

向导会问：

- **Vault 根目录**（默认自动探测 Obsidian，或 `~/Documents/Obsidian`）
- **笔记目录**（默认 `raw/notes`，相对 vault；也可绝对路径或 `~/...`）
- **状态目录**（默认 `~/.local/share/luhmann-card-notes`）

配置合并写入共享 `.mario-skills/.env`，不会覆盖其它技能的 key 和注释。之后所有调用都从这里读路径。

### 3. 使用

在 Claude Code / Agent 里直接说：

- "记录笔记：……"
- "写笔记：……"
- "笔记：……"

Agent 会提炼一句话主旨，调用脚本生成 `.md`，检索相近卡片，并询问是否建立双向链接。

也可以直接跑脚本：

```bash
printf '%s' "写作不是把想好的东西写下来，而是借写的过程把想法想清楚。" \
  | bash scripts/card_notes.sh write --title "写作是把模糊思考外化为可修改文本的过程"

bash scripts/card_notes.sh link --from "raw/notes/写作是把模糊思考外化为可修改文本的过程.md" \
  --to "raw/notes/另一张相关卡片.md"
```

## 配置

全部走共享 `.mario-skills/.env`。优先级：`process.env` → `<项目>/.mario-skills/.env` → `~/.mario-skills/.env` → 内置默认值；逐 key 独立解析。

| 键 | 默认 | 说明 |
|----|------|------|
| `VAULT_DIR` | `~/Documents/Obsidian` | vault 根。与 `diary-writer` / `book-enquire-reader` 等共用，写一次全部生效 |
| `NOTES_DIR` | `raw/notes` | 笔记目录。相对 `VAULT_DIR` 解析；也支持绝对路径和 `~/...` |
| `NOTES_STATE_DIR` | `~/.local/share/luhmann-card-notes` | 链接前备份等本地状态，不入 vault |

查配置来源：

```bash
bash scripts/card_notes.sh --config-info
bash scripts/card_notes.sh --config-info --json
```

完整样例见 [`examples/env.shared.example`](./examples/env.shared.example)。

## 命令

```bash
# 写入（正文从 stdin）
printf '%s' "<笔记原文>" | bash scripts/card_notes.sh write --title "<一句话主旨>"
bash scripts/card_notes.sh write --title "<主旨>" --dry-run <<< "<原文>"

# 双向链接
bash scripts/card_notes.sh link --from <path> --to <path>
bash scripts/card_notes.sh link --from <path> --to <path> --dry-run

# 配置（人跑）
bash scripts/card_notes.sh --init [--project] [--dry-run]
bash scripts/card_notes.sh --detect
bash scripts/card_notes.sh --config-info [--json]
```

stdout 始终是单行 JSON 回执；人读提示走 stderr。退出码：`0` 成功，`1` 运行期错误，`2` 配置/参数错误。

## 生成的卡片长什么样

```markdown
---
title: "写作是把模糊思考外化为可修改文本的过程"
created: 2026-12-20T14:30:00+08:00
tags:
  - 卢曼卡片
  - 卡片笔记
---

# 写作是把模糊思考外化为可修改文本的过程

<用户笔记原文，不改写>

## 相关链接

- [[raw/notes/另一张相关卡片]]
```

文件名即一句话主旨；`created` 是创建时间标签。建立双向链接后，两篇卡片的 `## 相关链接` 小节会各出现一条指向对方的 wikilink。

## 已知边界

- **相似度检索依赖 enquire-mcp，且限定在笔记目录内。** 脚本把 `NOTES_DIR` 转成 vault 相对路径作为 `obsidian_search` 的 `folder`。如果 `NOTES_DIR` 配到 vault 外面，写入仍可用，但 MCP 无法按 vault 相对目录检索，Agent 会如实告知相似检索不可用。
- **enquire-mcp 返回的 `score` 是混合检索（RRF）得分，不是 0~1 的余弦相似度。** 它用于排序候选；是否真的可链接仍需 Agent 结合标题和片段判断。没有可链接笔记时不返回候选。
- **不自动链接。** 即使检索到高分笔记，也必须先询问用户，得到确认后才调用 `link`。
- **链接写入直接改 markdown，不经过 MCP 写工具。** 脚本做了备份、幂等检查和失败回滚；enquire-mcp 的文件 watcher 会在之后重新索引。
- **同名主旨不覆盖。** 文件名碰撞返回 `note_exists`，由用户决定换主旨或手动合并。
- **文件名会清洗 Obsidian / 文件系统非法字符**（`/\:*?"<>|#^[]{}`）并限制在 80 字符内；清洗后的结果可能与主旨略有差异，回执里会给出实际 `title` 和 `path`。

## License

MIT — 见 [`LICENSE`](./LICENSE)。
