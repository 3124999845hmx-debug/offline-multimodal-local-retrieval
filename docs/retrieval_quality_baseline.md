# Windows 本地检索质量报告

实测时间（本机） 2026-11-24T21:56:35

固定语料为 5 份文档和 7 张图片。首页 15 个查询同时检索两类文件；以图搜图 4 个查询，其中 dog2.jpg 来自库外。运行使用临时目录和真实本地模型。

文档按每 40 个空白分隔项分块，以词频向量计算余弦相似度，多字中文串须在片段中连续出现。首页选定目录中的图片按文件名、子目录名和 MobileCLIP2-S0 画面向量检索，中文描述经本地翻译。默认示例模式另有标签检索，本表评估选择文件夹后的模式。

按文件去重。文档取首页前 10 个片段，图片取最多 20 个候选中的默认可见项；文字到图片和图片到图片的余弦展示线分别为 0.15、0.25，名称命中可直接显示。以图搜图排除图库内查询原图。合并排名沿用首页先文档后图片的顺序。

先累加各查询的文件判断再计算指标。精确率 P=TP/(TP+FP)，召回率 R=TP/(TP+FN)，F1=2TP/(2TP+FP+FN)，准确率 A=(TP+TN)/(TP+FP+FN+TN)。首位命中按有相关文件的查询计算。

本阶段暂定 P、R、F1 ≥90%，A ≥95%，逐组判定；任务简报另列核心模块单测覆盖率 ≥90%。这是已知本地样例的回归基准，正式 NQ、COCO 验证集及真实用户图库的独立评测仍待完成。

| 范围 | TP | FP | FN | TN | 精确率 | 召回率 | F1 | 准确率 | 首位命中 | 判定 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 首页文档 | 9 | 1 | 0 | 65 | 90.0% | 100.0% | 94.7% | 98.7% | 7/7 | 通过 |
| 首页图片 | 7 | 14 | 0 | 84 | 33.3% | 100.0% | 50.0% | 86.7% | 6/6 | 未达标 |
| 首页合并 | 16 | 15 | 0 | 149 | 51.6% | 100.0% | 68.1% | 91.7% | 12/13 | 未达标 |
| 以图搜图 | 3 | 3 | 0 | 19 | 50.0% | 100.0% | 66.7% | 88.0% | 3/3 | 未达标 |

| 范围 | 查询 | 预期相关 | 实际返回（有序） | 误检 | 漏检 |
|---|---|---|---|---|---|
| 首页文档 | 恒温传感器 | 巡检记录.pdf | 巡检记录.pdf | ∅ | ∅ |
| 首页图片 | 恒温传感器 | ∅ | ∅ | ∅ | ∅ |
| 首页合并 | 恒温传感器 | 巡检记录.pdf | 巡检记录.pdf | ∅ | ∅ |
| 首页文档 | 库房 | 巡检记录.pdf、交接清单.docx | 巡检记录.pdf、交接清单.docx | ∅ | ∅ |
| 首页图片 | 库房 | ∅ | office.jpg | office.jpg | ∅ |
| 首页合并 | 库房 | 巡检记录.pdf、交接清单.docx | 巡检记录.pdf、交接清单.docx、office.jpg | office.jpg | ∅ |
| 首页文档 | 折叠推车 | 交接清单.docx | 交接清单.docx | ∅ | ∅ |
| 首页图片 | 折叠推车 | ∅ | ∅ | ∅ | ∅ |
| 首页合并 | 折叠推车 | 交接清单.docx | 交接清单.docx | ∅ | ∅ |
| 首页文档 | 防潮包装袋 | 库存盘点.xlsx | 库存盘点.xlsx | ∅ | ∅ |
| 首页图片 | 防潮包装袋 | ∅ | ∅ | ∅ | ∅ |
| 首页合并 | 防潮包装袋 | 库存盘点.xlsx | 库存盘点.xlsx | ∅ | ∅ |
| 首页文档 | 7358 | 库存盘点.xlsx | 库存盘点.xlsx | ∅ | ∅ |
| 首页图片 | 7358 | ∅ | car.jpg、office.jpg、cat.jpg、chelsea.png | car.jpg、office.jpg、cat.jpg、chelsea.png | ∅ |
| 首页合并 | 7358 | 库存盘点.xlsx | 库存盘点.xlsx、car.jpg、office.jpg、cat.jpg、chelsea.png | car.jpg、office.jpg、cat.jpg、chelsea.png | ∅ |
| 首页文档 | markdown | sample2.md | sample2.md | ∅ | ∅ |
| 首页图片 | markdown | ∅ | office.jpg | office.jpg | ∅ |
| 首页合并 | markdown | sample2.md | sample2.md、office.jpg | office.jpg | ∅ |
| 首页文档 | metadata extraction | sample1.txt、sample2.md | sample1.txt、sample2.md | ∅ | ∅ |
| 首页图片 | metadata extraction | ∅ | office.jpg | office.jpg | ∅ |
| 首页合并 | metadata extraction | sample1.txt、sample2.md | sample1.txt、sample2.md、office.jpg | office.jpg | ∅ |
| 首页文档 | 证件照 | ∅ | ∅ | ∅ | ∅ |
| 首页图片 | 证件照 | ∅ | 微信截图.png、office.jpg、mountain.jpg、cat.jpg、chelsea.png、dog1.jpg | 微信截图.png、office.jpg、mountain.jpg、cat.jpg、chelsea.png、dog1.jpg | ∅ |
| 首页合并 | 证件照 | ∅ | 微信截图.png、office.jpg、mountain.jpg、cat.jpg、chelsea.png、dog1.jpg | 微信截图.png、office.jpg、mountain.jpg、cat.jpg、chelsea.png、dog1.jpg | ∅ |
| 首页文档 | 猫 | ∅ | ∅ | ∅ | ∅ |
| 首页图片 | 猫 | cat.jpg、chelsea.png | chelsea.png、cat.jpg | ∅ | ∅ |
| 首页合并 | 猫 | cat.jpg、chelsea.png | chelsea.png、cat.jpg | ∅ | ∅ |
| 首页文档 | 一辆汽车 | ∅ | ∅ | ∅ | ∅ |
| 首页图片 | 一辆汽车 | car.jpg | car.jpg | ∅ | ∅ |
| 首页合并 | 一辆汽车 | car.jpg | car.jpg | ∅ | ∅ |
| 首页文档 | 雪山 | ∅ | ∅ | ∅ | ∅ |
| 首页图片 | 雪山 | mountain.jpg | mountain.jpg | ∅ | ∅ |
| 首页合并 | 雪山 | mountain.jpg | mountain.jpg | ∅ | ∅ |
| 首页文档 | office | ∅ | ∅ | ∅ | ∅ |
| 首页图片 | office | office.jpg | office.jpg | ∅ | ∅ |
| 首页合并 | office | office.jpg | office.jpg | ∅ | ∅ |
| 首页文档 | a furry dog | ∅ | sample1.txt | sample1.txt | ∅ |
| 首页图片 | a furry dog | dog1.jpg | dog1.jpg | ∅ | ∅ |
| 首页合并 | a furry dog | dog1.jpg | sample1.txt、dog1.jpg | sample1.txt | ∅ |
| 首页文档 | 微信截图 | ∅ | ∅ | ∅ | ∅ |
| 首页图片 | 微信截图 | 微信截图.png | 微信截图.png、office.jpg | office.jpg | ∅ |
| 首页合并 | 微信截图 | 微信截图.png | 微信截图.png、office.jpg | office.jpg | ∅ |
| 首页文档 | 客机降落 | ∅ | ∅ | ∅ | ∅ |
| 首页图片 | 客机降落 | ∅ | ∅ | ∅ | ∅ |
| 首页合并 | 客机降落 | ∅ | ∅ | ∅ | ∅ |
| 以图搜图 | cat.jpg | chelsea.png | chelsea.png、dog1.jpg | dog1.jpg | ∅ |
| 以图搜图 | chelsea.png | cat.jpg | cat.jpg、dog1.jpg | dog1.jpg | ∅ |
| 以图搜图 | dog2.jpg | dog1.jpg | dog1.jpg、chelsea.png | chelsea.png | ∅ |
| 以图搜图 | car.jpg | ∅ | ∅ | ∅ | ∅ |

在项目根目录执行 `dart run tool/check_retrieval_quality.dart` 重建本报告。环境沿用 Windows 开发版及 tool/visual_deployment.md 中的三张外部测试图片。指标未达标时进程返回 1。
