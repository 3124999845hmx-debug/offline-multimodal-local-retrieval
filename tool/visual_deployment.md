# Windows MobileCLIP2-S0 deployment check

图库默认使用 Apple MobileCLIP2-S0。已有图库在第一次打开时提示刷新，重新编码后即可继续搜索。若要临时回到第一代，在启动应用前设置 `$env:VISUAL_MODEL='mobileclip-s0'`，重启应用并刷新图库。清除此变量即可恢复二代默认值。

重建二代需要 [Apple 权重与许可](https://huggingface.co/apple/MobileCLIP2-S0/tree/main)。将 `mobileclip2_s0.pt` 放在 `models/mobileclip2-s0/`，本次权重 SHA256 为 `bc3bc861baa680df2f9e3dc1aa0acbe5a21af21032df385026dda70c33505aa6`。第一代历史对照脚本和权重保留在原位置。

## 2026-11-24 视觉检索模型选型记录

决定继续使用 **Apple MobileCLIP2-S0** 作为 Windows 离线图库的默认模型。任务简报指定了 MobileCLIP 和 TensorFlow Lite，项目组选用二代 S0，以控制本地 CPU 建库时逐张编码的成本。同一份图片向量索引可用于文字搜图和以图搜图，照片无需人工添加标签。

- **选 S0 的依据。** S0 图像编码器有 1,140 万参数，同系列 S2 有 3,570 万。第一代和第二代 S0 的图像端参数量相同，二代在 38 个公开数据集上的平均成绩从 58.1% 提升到 59.7%。这些数字衡量公开基准上的表现，本项目的检索效果由本机样例单独验证。[Apple 官方评测](https://github.com/apple-aiml-research/ml-mobileclip#evaluation)
- **本机证据。** Windows、CPU 双线程、模型预热后，LiteRT 编码一张图片约 69 毫秒，编码一次文本约 41 毫秒，仅统计编码调用。本轮样例的完整排序与 PyTorch 参考版一致。例如，以图库外的猫照片 `chelsea.png` 查询，首位命中 `cat.jpg`。[本机对照结果](../build/visual-deployment-v2/results.json)
- **已知局限与备选。** 中文直接搜图曾出现首位误匹配，现有图库使用本地 OPUS-MT 翻译后再检索。2026 年 8 月的腾讯 WeMM-Embedding-2B 已做资料调研，尚无本机对照成绩。今后若重新评估，使用同一图库比较中文首位命中数、包含翻译的查询总耗时和峰值内存。[腾讯模型说明](https://huggingface.co/tencent/WeMM-Embedding-2B)

## 从 Android Studio 验收视觉图库

Windows 首页会同时搜索文档、图片元数据和当前视觉图库。首次搜索且尚未选择图库时，会为示例图片建立视觉索引。用示例图库验收时，在首页依次输入“猫”“车”“雪山”，预期分别看到 `cat.jpg`、`car.jpg`、`mountain.jpg`。

在视觉图库内，用图库自身的 `cat.jpg` 以图搜图，预期显示“没有明显匹配的图片”，展开后可查看另外四张低相似度候选。用图库外的 `chelsea.png` 查询，预期首位显示 `cat.jpg`。文字搜图和以图搜图的展示规则、精确率与召回率见[检索质量报告](../docs/retrieval_quality.md)。视觉图库可以展开低分候选。

在项目根目录运行 Windows 桌面目标，打开右上角「视觉图库」。选择 `data/sample_images`，首次索引应发现 5 张图片。用「按描述搜索」查询“一辆汽车”，查看英文译文、第一名缩略图、路径及余弦相似度。用「以图搜图」选择 `build/visual-fixtures/chelsea.png`，检查猫照片的排名。对同一个图库刷新时，未变的图片应显示为复用。用自己新建的测试图库验证增删改，刷新后再查看结果。

图库索引保存在当前用户的 `%LOCALAPPDATA%/OfflineMultimodalRetrieval/visual-library.sqlite3`。一次记住一个图库，切换文件夹会替换索引。刷新会扫描子目录并按文件大小和修改时间判断变化；修改内容但同时保留大小和修改时间的文件可能需要切换图库后重新建立索引。单文件读取失败会提示跳过，目录访问错误会回滚该次刷新。搜索展示最多 20 张候选，选图库内图片作为查询时排除该文件。

本地进程通过标准输入输出服务于 Flutter。当前 Windows 开发版依赖本项目的 `.venv-mobileclip`、OPUS-MT 翻译模型和本地 S0 编码器。普通查询走 LiteRT，中文先用本机 OPUS-MT 翻译。关闭图库后模型进程退出。第一次配置或重新生成编码器后，运行：

```powershell
New-Item -ItemType Directory -Force models/mobileclip2-s0-lite | Out-Null
Copy-Item build/visual-deployment-v2/image.tflite,build/visual-deployment-v2/text.tflite models/mobileclip2-s0-lite
.\.venv-mobileclip\Scripts\python.exe -m pip install --only-binary=:all: --no-deps --target models/litert-runtime ai-edge-litert==2.4.0
```

当前电脑已完成配置。模型和推理库位于 `models`，不会被 Flutter 清理构建目录时删除。下列联测使用临时图库和临时数据库，通过与界面相同的 Dart 服务验证真实模型；需保留下文的 Chelsea 图片测试素材。

```powershell
flutter test --no-pub
dart run tool/check_visual_library.dart
.\.venv-mobileclip\Scripts\python.exe -X utf8 tool/check_visual_model_upgrade.py
flutter build windows --debug --no-pub
```

## 重建编码器与参考输入

Run these commands from the project root using the local MobileCLIP2-S0 and OPUS-MT weights under `models`. This check uses two independent Windows Python environments. Generated files under `build` can be recreated after a clean.

Prepare public test photos once with PowerShell. The dog images come from torchvision v0.22.0 and Chelsea from scikit-image v0.24.0.

```powershell
New-Item -ItemType Directory -Force build/visual-fixtures | Out-Null
foreach ($name in 'dog1.jpg', 'dog2.jpg') {
    Invoke-WebRequest "https://raw.githubusercontent.com/pytorch/vision/v0.22.0/gallery/assets/$name" -OutFile "build/visual-fixtures/$name"
}
Invoke-WebRequest 'https://raw.githubusercontent.com/scikit-image/scikit-image/v0.24.0/skimage/data/chelsea.png' -OutFile build/visual-fixtures/chelsea.png
```

With a local 64-bit Python 3.13, create the converter environment once if missing:

```powershell
py -3.13 -m venv build/venv-tflite
.\build\venv-tflite\Scripts\python.exe -m pip install tensorflow==2.21.0
```

Generate PyTorch reference inputs and embeddings, export the fixed-shape inference graphs, then convert and compare both encoders locally:

```powershell
.\.venv-mobileclip\Scripts\python.exe -X utf8 tool/visual_deployment_reference.py
.\.venv-mobileclip\Scripts\python.exe -X utf8 tool/export_visual_graph.py
.\build\venv-tflite\Scripts\python.exe -X utf8 tool/convert_mobileclip_s0.py
.\build\venv-tflite\Scripts\python.exe -X utf8 tool/compare_visual_deployment.py
```

The comparison checks matching top-ranked files and minimum paired embedding cosine of 0.999. See `build/visual-deployment-v2/results.json` for v2 and `build/visual-deployment/results.json` for v1. Times are warm encoder calls with two CPU threads, excluding translation, preprocessing and index lookup.
