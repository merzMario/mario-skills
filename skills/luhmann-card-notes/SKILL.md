---
name: luhmann-card-notes
description: 卢曼卡片学习法（卢曼卡片笔记法 / Zettelkasten）记录笔记。当用户说"记录笔记 / 写笔记 / 笔记 / 记笔记 / 卡片笔记 / 知识卡片 / 记录一个想法 / 记一下"等任何与笔记相关的词语时使用。首次使用需要用户运行一次 --init 指定笔记目录（默认 Obsidian vault 的 raw/notes/），脚本写入 mario-skills 共享配置；随后由脚本生成以一句话主旨命名的 .md 卡片并添加创建时间标签，再用 enquire-mcp 在笔记目录内按相似度找出最多 5 篇可链接笔记，经用户确认后建立双向链接。
---

# 卢曼卡片学习法（luhmann-card-notes）

> 一张卡片 = 一个原子想法。文件名就是这句话本身；写完之后用 enquire-mcp 找同主题卡片，问过用户再连双向链接。

---

## 一、首次使用（必须由人执行一次）

配置文件是 mario-skills 共享的 `.mario-skills/.env`。首次调用发现 `error:"config_not_found"` 时，**不要自己写配置、不要直接跑 `--init`**，让用户在他的终端执行：

```bash
bash <skill-dir>/scripts/card_notes.sh --init            # 写 ~/.mario-skills/.env
bash <skill-dir>/scripts/card_notes.sh --init --project  # 写 <cwd>/.mario-skills/.env
bash <skill-dir>/scripts/card_notes.sh --init --dry-run  # 预演，不写盘
bash <skill-dir>/scripts/card_notes.sh --detect          # 只列本机 Obsidian vault
```

向导会问三件事：

1. **Vault 根目录**（自动探测 Obsidian 配置；默认 `~/Documents/Obsidian`）
2. **笔记目录**（默认 `raw/notes`，相对 vault；也可输入绝对路径或 `~/...`）
3. **状态目录**（默认 `~/.local/share/luhmann-card-notes`，存链接前备份）

确认后，脚本把 `VAULT_DIR`、`NOTES_DIR`、`NOTES_STATE_DIR` 合并写入 `.mario-skills/.env`（保留其他技能已有的 key 和注释），并创建笔记目录。**这一步之后不需要再配置。** 用户之后想改路径，重跑一次 `--init` 即可。

> ⚠️ **不要在 LLM 调用里跑 `--init` / `--detect`。** 它们是给真人在终端跑的。`--dry-run` 同理。找配置来源用 `--config-info`：
>
> ```bash
> bash <skill-dir>/scripts/card_notes.sh --config-info
> bash <skill-dir>/scripts/card_notes.sh --config-info --json
> ```

---

## 二、配置读取顺序

优先级从高到低（逐 key 独立解析）：

| # | 层 | 位置 |
|---|----|------|
| 1 | 进程环境 | `VAULT_DIR=/x bash card_notes.sh ...` |
| 2 | 项目级 `.env` | `<cwd>/.mario-skills/.env` |
| 3 | 用户级 `.env` | `~/.mario-skills/.env` |
| 4 | 内置默认值 | `VAULT_DIR=~/Documents/Obsidian`，`NOTES_DIR=raw/notes` |

本 skill 拥有的键：

| 键 | 默认 | 说明 |
|----|------|------|
| `VAULT_DIR` | `~/Documents/Obsidian` | vault 根。与其它 mario 技能共用 |
| `NOTES_DIR` | `raw/notes` | 相对 `VAULT_DIR`；也可写绝对路径或 `~/...` |
| `NOTES_STATE_DIR` | `~/.local/share/luhmann-card-notes` | 备份等本地状态，不在 vault 内 |

`.env` 是**解析**的，绝不 `source`。不要自己读、打印或改写 `.env`。

---

## 三、完整工作流（每次记录笔记都按顺序走）

### 第 1 步：提炼一句话主旨（卢曼卡片命名规则）

根据用户笔记内容，提炼**一句**主旨作为文件名。必须满足：

- **一个原子想法**：只表达一条观点，不要把多个主题塞进标题
- **完整陈述句**：有主语和谓语，能独立读懂，不依赖上下文
- **写出判断/洞见**，不是宽泛主题词
- **不用问句、不带文件系统非法字符**（`/ \ : * ? " < > | # ^ [ ] { }`）；脚本会兜底清洗
- 建议 15–40 个汉字，不超过 80 字符；不加书名号、句号结尾

| 差（主题词） | 好（一句话主旨） |
|--------------|------------------|
| 写作 | 写作是把模糊思考外化为可修改文本的过程 |
| 复盘 | 复盘的价值在于把经验变成下一次可复用的判断 |
| 习惯 | 习惯靠环境提示维持，而不是靠意志力 |

只提炼标题，**不要改写、分析或删减用户的笔记正文**。

### 第 2 步：调用脚本写卡片

所有文件操作由脚本完成。**不要自己拼 markdown、不要直接写 `.md`、不要用 shell heredoc 造文件。**

```bash
printf '%s' "<用户笔记原文>" | bash <skill-dir>/scripts/card_notes.sh write --title "<一句话主旨>"
```

脚本会：在 `NOTES_DIR` 下创建 `<主旨>.md`；写入 YAML frontmatter（`title`、`created` 创建时间标签、`tags`）；加上 `# 主旨` 标题、用户原文和空的 `## 相关链接` 小节；返回 JSON 回执。已存在同名文件时不会覆盖，返回 `note_exists`。

预演（不落盘，仅在需要展示路径时用）：

```bash
bash <skill-dir>/scripts/card_notes.sh write --title "<主旨>" --dry-run <<< "<内容>"
```

回执关键字段：`ok`、`action`、`path`（vault 相对路径，或在 vault 外时为绝对路径）、`abs_path`、`title`、`created`、`search_folder`、`notes_dir`。

### 第 3 步：读回执

- `ok:true, action:"created"` → 继续第 4 步
- `error:"config_not_found"` → **不要自动 `--init`**；把 `searched` 数组原样告诉用户，让他跑一次 `--init`
- `error:"note_exists"` → 告诉用户已有同名卡片，请用户换一个更具体的主旨或手动编辑
- `error:"content_empty"` / `"title_required"` → 让用户补上笔记内容或确认主旨
- 其他 `ok:false` → 把 `error` 与 `message` 转述给用户

### 第 4 步：用 enquire-mcp 在笔记目录找相近卡片

写盘成功后，用 enquire-mcp 的 `obsidian_search` 在 `search_folder` 内检索与刚写卡片主题相近的**已有**笔记：

```text
obsidian_search(
  query="<主旨 + 正文里的 2~4 个关键概念>",
  folder="<回执里的 search_folder>",
  limit=10
)
```

规则：

1. `folder` 必须是回执里的 `search_folder`（如 `raw/notes`），**限定在笔记目录内**。若 `search_folder` 为空（笔记目录在 vault 外或就是 vault 根），说明无法按目录限定检索，直接告诉用户相似检索不可用，不要伪造结果。
2. 结果通常在 `matches` 数组里，每项有 `path`、`title`、`score`（相似度/相关性得分）、`snippet`。
3. **排除刚写入的这篇**（`path` 等于回执的 `path`）。
4. 按 `score` 从高到低排序，**只保留与当前主题确实相近、可建立链接的前 5 篇**。低于噪声/主题无关的结果丢弃。
5. **如果没有任何可链接的笔记，就不要列出候选、不要询问是否链接**；只告诉用户卡片已保存，没有找到相近笔记。
6. 如果 MCP 工具不可用，可退回 CLI：`enquire-mcp query --vault "<VAULT_DIR>" "<查询>" --json`，再自己按 `search_folder` 前缀过滤结果。仍然遵守排除自己、取前 5 的规则。

有候选时，向用户展示（按分数降序）：

```text
找到以下相近卡片：
1. <标题>  — 相似度 <score> — <path>
   <snippet 摘要>
...
是否建立链接？可以回复编号（如 1、3）、all，或 no。
```

**必须先问用户，不得自动建立链接。** 用户选择 `no` 时到此结束。

> ⚠️ 不要因为自己觉得相关就跳过询问；不要编造 `score` 或候选。分数只能来自 enquire-mcp 返回。

### 第 5 步：用户确认后建立双向链接

用户选定要链接的卡片后，对每一篇调用：

```bash
bash <skill-dir>/scripts/card_notes.sh link --from "<新笔记 path>" --to "<候选笔记 path>"
```

- `--from` 用第 2 步回执里的 `path`；`--to` 用 enquire-mcp 返回的 `path`（vault 相对路径可直接用）。
- 脚本会校验两篇笔记都在 `NOTES_DIR` 内，在两边 `## 相关链接` 小节各追加一条 `[[...]]` wikilink，并先备份到状态目录；幂等，重复调用返回 `already_linked`。
- 不要手工编辑两个 `.md` 去加链接；不要只改一边。
- 回执 `ok:true, action:"linked"` → 告诉用户已建立双向链接及两边路径；`already_linked` → 说明已存在；`scope_error` / `note_not_found` → 原样转述错误。

多篇确认时依次调用即可（不要并发改同一篇新笔记，避免互相覆盖）。

---

## 四、错误处理速查

| 症状 / `error` | 动作 |
|-----------------|------|
| `config_not_found` | 把 `searched` 原样转述，让用户跑 `--init`；不要代跑 |
| `vault_dir_not_found` | 让用户用 `--config-info` 核对 `VAULT_DIR` |
| `note_exists` | 已有同名卡片；请用户换更具体的主旨或手动编辑，**不要覆盖** |
| `content_empty` / `title_required` | 让用户补充内容 / 确认一句话主旨 |
| `note_not_found` | `--from`/`--to` 路径无法解析；用回执或搜索返回的 path |
| `scope_error` | 目标笔记不在 `NOTES_DIR` 内；不要链接目录外的文件 |
| `backup_failed` | 没有修改任何文件；检查 `NOTES_STATE_DIR` 权限 |
| 搜索无结果 / `search_folder` 为空 | 告诉用户没有可链接笔记或无法限定目录，不要编造候选 |

---

## 五、绝对禁止

- ❌ 在 LLM 调用里执行 `--init` / `--detect` / `--init --dry-run`
- ❌ 自己读、打印、回显或往 `.mario-skills/.env` 写任何东西（包括注释）；那是人负责的共享凭据文件
- ❌ 当 `config_not_found` 时用环境变量临时绕过或直接写文件 —— 让用户完成初始化
- ❌ 自己拼 frontmatter、标题和正文去写 `.md`，或绕过脚本改笔记
- ❌ 改写、分析、删减用户笔记原文（只提炼文件名主旨）
- ❌ 覆盖已存在的同名卡片
- ❌ 不调用 enquire-mcp 就编造相似度得分或候选；分数只能来自工具返回
- ❌ 漏传 `folder`（当 `search_folder` 非空时）导致搜到笔记目录之外的笔记
- ❌ 未经用户确认就建立链接；或只写单向链接
- ❌ 链接 `NOTES_DIR` 之外的笔记
- ❌ 把新笔记自己也列入候选
