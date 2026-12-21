# Windows 检索开发进度 · 2026 年 12 月 16 日至 17 日

**后台语义建库与连续搜索通过本轮功能回归。整库质量和性能验收为 PARTIAL。** Windows 用户选择本地目录后，可以在 BERT 建库期间继续搜索、暂停、恢复或取消。基础文件扫描与解析仍需等待。修改前的本地恢复点为 `codex/pre-background-20261216`（`1e13786`）。

## 本轮工作

| 文件 | 主要变化 |
|---|---|
| [首页](../lib/screens/search_screen.dart) | 文件名和正文先显示，图片与语义分开处理。只允许最新查询更新界面，切换目录和清空会使旧查询失效。 |
| [语义服务](../lib/services/document_semantic_search.dart) | 串行调用本机工作进程，同一索引上的连续查询共享建库任务，跳过过时查询。提供进度、暂停、恢复和取消控制。 |
| [BERT 工作进程](../tool/document_semantic_worker.py) | 分批写入 Chroma，计算向量时释放图文共享库的锁。每批最多 32 个片段，每完成一个片段检查一次 1.5 秒预算。批次完成后可暂停，单个长片段可能超过预算。通过版本标记阻止旧任务覆盖更新的索引。 |
| [后台交互测试](../test/background_search_test.dart)、[匹配测试](../test/document_evidence_test.dart)、[模型与数据库测试](../tool/check_background_index.py) | 补充连续搜索、取消、重启续建、目录隔离、并发访问、分组分页和版本号边界测试。 |
| [使用说明](../README.md)、[质量报告](retrieval_quality.md) | 补充建库操作说明，保存固定回归集的最新测试记录。 |

保留 BERT-base、CPU TFLite、MobileCLIP2-S0、Chroma 和 SQLite。优先解决等待时不能操作、图文库锁竞争、任务中断后重复计算的问题。单次建库只缓存完全相同的分词窗口，最多 1,024 个窗口，保持原有分块、归一化和排序规则。未更换模型或增加运行时依赖。

## 真实目录对照

同一台 Windows 开发机，沿用 12 月 14 日的 40 条查询和预期文件编号。采用保留相对目录的临时副本。纳入 149 份文件，含 99 份 XLSX、28 份 PDF、18 份 DOCX 和 4 张 JPG。146 份有可搜索正文，共 2,439 个片段，3 张照片无可用正文。4 张图片均已进入视觉索引。排除一个 ZIP，所有 150 个原文件在本轮测试前后 SHA-256 一致。

| 服务层指标 | 上次 | 本次 |
|---|---:|---:|
| 基础索引 | 19.95 秒 | 19.60 秒 |
| 未改目录刷新 | 3.43 秒 | 3.92 秒 |
| 首次 BERT 建库及首次查询，另计基础索引 | 22 分 59 秒 | 13 分 50 秒 |
| 后续 39 条查询 P50 / P95 | 163 / 293 毫秒 | 111 / 225 毫秒 |
| 后续 39 条查询 P99，含首次视觉模型调用 | 14.63 秒 | 10.11 秒 |
| 结果集合完全正确 | 39/40 | 39/40 |
| 按全部返回文件统计的精确率 / 召回率 / F1 | 99.32% / 100% / 99.66% | 99.32% / 100% / 99.66% |

本次与上次逐条比较，名称、关键词、语义扩展、图片及合并结果的文件编号与顺序全部一致。28 条有答案查询首位均正确，12 条无答案查询均返回空。合计正确命中 145 次，误报 1 次，漏检 0 次。「证件照」返回 3 张正确照片，还带出 1 份正文含该词的 PDF。按找照片的标注意图判为误报，严格验收脚本返回 1。

3 条宽泛查询分别有 39、20、56 份相关文件。前十项都相关，平均 Recall@10 为 31.17%，达到这组查询的理论上限。其余 25 条有答案查询的 Recall@10 为 100%。文件名或正文提及关键词即纳入宽泛查询标注，部分标注依据与检索服务使用相同的解析器。这组数据适合检查回归，不能替代独立人工标注或正式大规模评测。

本次首次查询比上次少用约 9 分 9 秒，早期另一次不同版本基线约 12 分 43 秒。各次运行的机器负载不同，只有单次对照，不能推断一般提速比例。按输入片段数除以本次语义阶段总耗时约为 2.94 片段/秒，低于项目参考目标 10 片段/秒。该估算包含模型启动、去重、数据库和查询开销。两组各 24 个合成片段的单次对照中，不同窗口从 2.63 秒到 2.61 秒，共享开头从 2.39 秒到 1.29 秒。计时不含 Flutter 绘制。整库脚本顺序调用服务，界面并发行为由独立测试覆盖。

[上次整库记录](../build/rc-audit/whole-semantic-final.json) · [本次整库记录](../build/rc-audit/dec16-whole.json) · [前十项和耗时](../build/rc-audit/dec16-ranking.log) · [合成对照前](../build/rc-audit/dec16-bench-before.log) · [合成对照后](../build/rc-audit/dec16-bench-after.log)

## 工程验收

| 验收项 | 最终结果 |
|---|---|
| [Flutter 回归](../build/rc-audit/dec16-verified-flutter.log) | PASS，改前 29/29，改后 37/37，0 失败，0 跳过。LCOV 收录 Dart 行命中 1,216/1,412，约 86.12%。不含 Python 或 Java。 |
| [检索质量回归](../build/rc-audit/dec16-final-quality.log) | PASS，14/14 组。 |
| [后台任务](../build/rc-audit/dec16-interrupt.log) | PASS，3/3 项，覆盖中断恢复、同库图文读写和多窗口冲突。 |
| [模型一致性](../build/rc-audit/dec16-model-parity.log)及[语义留出样本](../build/rc-audit/dec16-holdout.log) | PASS，3 组向量最低余弦 0.99999994，8 条合成查询首位正确或正确返回空。 |
| [改动文件静态检查](../build/rc-audit/dec16-verified-analysis.log)及[项目检查](../build/rc-audit/dec16-verified-project-analysis.log) | 改动的 4 个 Dart 文件无问题。项目扫描 0 错误、0 警告和 139 条 info。 |
| [Windows Release](../build/rc-audit/dec16-verified-build.log) | PASS，本机构建成功。干净机器独立运行与桌面人工验收为 NOT RUN。 |

开发期间新增测试曾出现类型推断错误和模拟时钟等待真实文件操作超时。显式声明测试替身的类型，并在真实事件循环上等待文件读取后，完整回归通过。保留了原有断言和验收标准。

## 复核方法

在项目根目录使用已配置的 Windows 本地开发环境。整库复测需使用本机私有标注清单，目录映射不随仓库发布。以下日志均位于本机 build 目录，清理构建目录后需重新生成。

```powershell
flutter test --no-pub --reporter expanded --coverage
dart analyze lib test tool
dart tool/check_retrieval_quality.dart
dart tool/check_document_semantic.dart --holdout
.\models\semantic-runtime\Scripts\python.exe -X utf8 tool/check_document_bert.py
.\models\semantic-runtime\Scripts\python.exe -X utf8 tool/check_background_index.py
dart tool/check_labeled_folder.dart $privateManifest build/rc-audit/recheck.json --profile
.\.venv-mobileclip\Scripts\python.exe -X utf8 tool/evaluate_rankings.py build/rc-audit/dec16-whole.json -k 10
flutter build windows --release --no-pub
```

人工复核时，在 Android Studio 选择 Windows，完整重启应用。选择尚未建立语义索引的文件夹，开启文档语义扩展，查询一个关键词结果少于 10 个片段的词。观察进度，暂停后搜索其他关键词，确认名称和正文仍更新。恢复后确认只显示最新查询结果。再次建库时取消或切换目录，检查旧结果没有重新出现。已有完整缓存时可直接复用，可能看不到暂停按钮。

## 剩余工作

优先缩短不同内容的首次编码耗时，继续测量长片段和首次视觉推理。随后处理照片与正文提及同一词时的结果筛选。十万文件规模、独立数据集、长时间稳定性、无障碍和跨平台安装验收仍未完成。
