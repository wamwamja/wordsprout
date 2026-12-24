# ECDICT 离线词典数据

WordSprout 的离线查词使用 [ECDICT](https://github.com/skywind3000/ECDICT)
1.0.28 的 SQLite 发布包，裁剪后随应用一起分发。查词完全离线，只读打开，和用户
数据库相互独立。v1.5.1 起支持英文→中文和中→英双向查词。

## 数据来源

- 上游项目：<https://github.com/skywind3000/ECDICT>
- 版本：1.0.28
- 发布包：<https://github.com/skywind3000/ECDICT/releases/download/1.0.28/ecdict-sqlite-28.zip>
- 原始文件：发布包中的 `stardict.db`（全量约 812 MB，约 340 万词条）

## 许可证

ECDICT 以 MIT License 发布，Copyright (c) 2025 Linwei。发布包内附带 LICENSE/README
时，生成脚本会把它们一并复制到本目录；分发应用时请保留这些文件与声明。

## 生成方式

```bash
./scripts/setup/fetch_ecdict.sh
```

发布包内附带 `LICENSE`。脚本会：

1. 如果 `.tooling/ecdict-sqlite-28.zip` 不存在，就从上面的 GitHub Release 下载；
2. 默认下载源使用脚本内的 SHA-256 校验压缩包，随后用 Python `zipfile` 读取；
3. 解压出 `stardict.db`，保留常用核心词条：
   - `collins`/`bnc`/`frq` 任一非零，或 `oxford` 非零，或带考试标签；
   - 加上这些词的 `exchange` 变形（过去式、复数、比较级等），以及反过来标注
     `0:<原形>` 的不规则变形（`were`、`gotten`）；
4. 丢弃带空格的多词条目：录入框一次只记一个单词，这些条目无法被查询；
5. 保留 `stardict(word, phonetic, translation, definition)` 四列，并为 `word`
   建立 `COLLATE NOCASE` 索引；
6. 从常用词的中文释义切分出词条，建立 `stardict_cn(term, word, rank)` 反向索引；
7. 把结果写入 `resources/ecdict/ecdict.sqlite`，并打印词条数和文件大小。

脚本可重复执行；已经生成过的数据库会被安全覆盖。

## 体积与版本管理

裁剪后的数据库为 33,251,328 字节（约 32 MiB，108,357 词条）：
`stardict` 保存英文词头和释义，`stardict_cn` 保存 138,227 条中文反查索引。
原库 340 万条里的长尾术语和 204 万条多词短语不再随包分发。
`resources/ecdict/*.sqlite` 已加入 `.gitignore`，**不要提交到 git**。WordSprout 的
发布应用包会附带该数据库文件；打包时必须把它复制进应用资源目录（例如 macOS 的
`Contents/Resources/ecdict/`），否则应用会降级为手动填写释义。

## 查询约定

`Dictionary` 只做只读查询：

- 英文输入：去掉首尾空白、忽略大小写、精确匹配 `word`，按 `word` 排序；
- 中文输入：先精确匹配 `stardict_cn.term`，再按前缀补足候选，按词条长度和常用度排序；
- 中文反查只索引常用词原形，不索引变形，避免「银行」返回 `banks`；
- 中文释义保留 ECDICT 原始的多行文本。
