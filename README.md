# Offline Multimodal Local Retrieval System

A Flutter Windows application for offline document and image retrieval.

The validated implementation runs on Windows desktop and supports:

```text
TXT, Markdown, text-layer PDF, DOCX and XLSX content retrieval
+
JPG, JPEG, and PNG metadata and MobileCLIP2-S0 visual retrieval
```

### Windows 图文向量索引

选择同一个本地文件夹后，图片刷新和文档语义扩展使用同一目录专属的 Chroma 库，MobileCLIP 图片与 BERT 文档片段分集合存储。已有图片从 SQLite 复用向量；旧版文档集合按片段内容以及模型版本复用。SQLite 图片缓存保留，用于精确打分、小图库查询和 Chroma 故障回退。

小于 256 张的图库直接做精确搜索。较大的图库用 HNSW 取最多 80 个视觉候选；首页额外查找匹配的相对路径，再检查文件可读性和修改时间、精确打分并排除查询原图。建议刷新一次已有图库以同步图片集合。安装依赖沿用下文 Windows 中文文档语义扩展的运行环境。

2026-12-02 本机对照中，7 个示例图片查询的结果、顺序、分数和低分候选均与旧版一致。使用 512 维随机向量、真实临时文件和每组 15 个查询，256 条记录的 P95 从 237.07 ms 降至 120.16 ms，2,048 条从 1,199.06 ms 降至 121.41 ms，两组前十项与精确基线的平均重合率均为 100%。计时覆盖图库以图搜图的候选查找、文件校验和打分，使用预先计算的查询向量，不含图像编码、首页文件名扫描、翻译和界面渲染。2,048 条的首次同步另耗时 2.00 秒。该规模测试不测真实照片的语义准确率。[对照脚本](tool/check_image_chroma.py) · [测试输出](build/rc-audit/chroma-image-final.log)

### Windows 文档检索验收

使用现有项目 Python 环境，将文档依赖安装到独立目录。本机已配置，重建环境时运行一次：

```powershell
.\.venv-mobileclip\Scripts\python.exe -m pip install --only-binary=:all: --target models/document-runtime -r tool/document-requirements.txt
```

DOCX 主路径使用 Apache Tika 3.4.0。初次配置使用 JDK 17 或以上版本；可使用 Android Studio 的 JBR。本机的准备命令如下，其他机器请替换 JDK 路径：

```powershell
.\.venv-mobileclip\Scripts\python.exe tool/prepare_tika.py --java-home 'D:/Android Studio/jbr' --download
```

离线安装可将 `--download` 替换为 `--jar '本地路径/tika-app-3.4.0.jar'`。准备程序用固定 SHA-512 核对官方 JAR，编译解析适配器，并在项目的 `models/tika-runtime` 保存本机 Java 路径。索引时只在遇到需解析的 DOCX 后启动 Java，通过本地管道传递内容；同一批次复用进程。旧环境缺少 Tika 组件时，解析详情会提示已使用兼容解析器。更换 JDK 路径后需要重新运行准备命令。

在首页点击「选择搜索文件夹」，选择 `data/document_acceptance`。搜索「恒温传感器」验证 PDF 第二页正文，搜索「折叠推车」验证 Word 表格，搜索「防潮包装袋」或「7358」验证 Excel 第二张工作表。首页同时索引选定目录及其子目录中的文档和图片，本次会话中可点刷新重新建索引。Windows 环境下无文字层的 PDF 页会尝试本地 OCR。Excel 公式单元格读取文件中已保存的计算结果。下文的周报和原型总结记录早期版本。

当前 Windows 首页使用内存倒排索引检索文档。选择文件夹后，程序在后台为文本片段建立索引，查询时按实际出现的词项查找片段。刷新时重新读取当前目录。[大目录性能实测](docs/text_index_scale.md) · [文档与图片检索质量](docs/retrieval_quality.md)

### Windows 中文文档语义扩展

选择本地文件夹并启用「文档语义扩展」后，文件名和正文匹配会先显示。首次需要 BERT 时，页面显示已就绪的去重片段数量。建库期间可以继续搜索，最新查询会在索引就绪后补全语义结果。关键词已命中至少 10 个片段时，当前查询会直接使用关键词结果。

「暂停建库」在当前批次写完后生效，点击「继续建库」可恢复。「取消建库」会关闭语义扩展，保留关键词搜索。清空、刷新或切换文件夹也会停止旧任务。下次启用时会复用同目录、同模型下已经写入的向量。超长片段可能延长单次暂停的等待时间。[后台建库测试与复测步骤](docs/background_indexing.md)

首页选择文件夹后勾选「文档语义扩展」即可使用。首次语义查询将已解析的片段交给本机 CPU 编码。以后复用当前目录和同一模型版本下的向量。词项命中优先，剩余位置显示标为「语义相似」的候选。默认关闭，适合先用关键词检查文件名、正文或 OCR。库保存在 `%LOCALAPPDATA%/OfflineMultimodalRetrieval/document-chroma`。

本机已安装运行环境。重建时使用 Python 3.13、项目已有的 Windows LiteRT 运行库以及同版本中文 BERT。将 `config.json`、`tokenizer.json`、`vocab.txt`、`model.safetensors` 放入 `models/bert-base-chinese`。转换程序核对权重 SHA-256。原始权重仅用于转换和对照；搜索使用本地分词文件及导出的 TFLite 编码器。[固定模型版本](https://huggingface.co/google-bert/bert-base-chinese/tree/8f23c25b06e129b6c986331a13d8d025a92cf0ea)

```powershell
.\.venv-mobileclip\Scripts\python.exe -m venv models/semantic-runtime
.\models\semantic-runtime\Scripts\python.exe -m pip install -r tool/document-semantic-requirements.txt
.\build\venv-tflite\Scripts\python.exe -X utf8 tool/convert_document_bert.py
.\models\semantic-runtime\Scripts\python.exe -X utf8 tool/check_document_bert.py
dart run tool/check_document_semantic.dart
dart run tool/check_document_semantic.dart --holdout
```

### Original prototype report

The following report describes the earlier metadata-based image-search prototype.

---

## 1. Project Overview

The system helps users search content stored on their own devices without uploading files to a cloud retrieval service.

The final prototype supports two retrieval branches.

### Text Retrieval Branch

```text
TXT and Markdown files
→ File parsing
→ Text processing
→ Text chunking
→ Term-frequency vectors
→ Cosine similarity
→ Ranked text results
```

### Image Retrieval Branch

```text
JPG, JPEG, and PNG files
→ image_metadata.json
→ Image descriptions and tags
→ Term-frequency vectors
→ Cosine similarity
→ Ranked image results
→ Local image thumbnails
```

One user query can return both text and image results.

Unsupported PDF files are detected and skipped safely.

---

## 2. Project Purpose

The project is not intended to replace Microsoft 365, WPS Office, or a complete document-management platform.

Its core purpose is:

```text
Local content loading
→ Local content processing
→ Local indexing
→ Query matching
→ Ranked text and image result display
```

The project focuses on:

- Offline-first retrieval
- Local privacy
- Modular architecture
- Flutter Windows desktop development
- Deterministic retrieval behaviour
- Accessible user-interface design
- Future multimodal extensibility
- Open-source software delivery

---

## 3. Current Features

### 3.1 Text Retrieval

The text-retrieval branch includes:

- TXT file parsing
- Markdown file parsing
- Safe unsupported-file handling
- Text cleaning and normalisation
- Keyword search
- Ranked keyword search
- Text chunking
- Shared vocabulary generation
- Term-frequency vector generation
- Query-vector generation
- Cosine-similarity calculation
- Ranked text-result display

### 3.2 Image Retrieval

The image-retrieval branch includes:

- JPG image support
- JPEG image support
- PNG image support
- Local image metadata loading
- Image-file existence validation
- Image description and tag processing
- Metadata-based text-to-image retrieval
- Ranked image-result display
- Local image-thumbnail display
- Image filename display
- Image description display
- Image tag display
- Local image-path display

### 3.3 Flutter User Interface

The Flutter interface includes:

- Unified query field
- Search button
- Clear button
- Reload button
- Enter-key search
- Loading state
- Ready state
- Empty-query validation
- Empty-result feedback
- Text-result section
- Image-result section
- Result ranking
- Similarity-score display
- Local source-path display
- Basic accessibility semantics

### 3.4 Testing and Documentation

The project includes:

- Command-line pipeline tests
- Eleven image-related automated tests
- Three Flutter widget tests
- Fourteen final automated tests
- Weekly progress reports
- API interface documentation
- Software test reports
- User guide
- System architecture document
- Personal summary report
- MIT licence

---

## 4. Current Retrieval Workflow

The final application uses one text query.

```text
User query
├── Text retrieval
│   ├── TXT results
│   └── Markdown results
└── Image retrieval
    ├── JPG results
    ├── JPEG results
    └── PNG results
```

The complete workflow is:

```text
Local files
→ Content or metadata loading
→ Text normalisation
→ Vector generation
→ Cosine-similarity calculation
→ Ranked text and image results
→ Flutter Windows interface
```

---

## 5. Technology Stack

| Area | Technology |
|---|---|
| User Interface | Flutter |
| Programming Language | Dart |
| Validated Target | Windows desktop |
| Local File Access | `dart:io` |
| Text Representation | Normalised term-frequency vectors |
| Similarity Method | Cosine similarity |
| Image Representation | Description and tags |
| Testing | `flutter_test` |
| Static Analysis | Flutter analyzer |
| Version Control | Git |
| Remote Repository | GitHub |
| Documentation | Markdown |
| Development Environment | Android Studio |
| Windows Toolchain | Visual Studio C++ desktop tools |

---

## 6. Supported File Types

| File Type | Extension | Current Status |
|---|---|---|
| Plain text | `.txt` | Supported |
| Markdown | `.md` | Supported |
| JPG image | `.jpg` | Supported |
| JPEG image | `.jpeg` | Supported |
| PNG image | `.png` | Supported |
| PDF | `.pdf` | Detected and safely skipped |
| Word document | `.docx` | Not implemented |
| PowerPoint | `.pptx` | Not implemented |
| Scanned document | Various | OCR not implemented |

When an unsupported PDF is detected, the terminal may display:

```text
Unsupported file type skipped: sample3.pdf
```

This is expected behaviour and does not indicate application failure.

---

## 7. Project Structure

```text
offline_multimodal_retrieval/
├── android/
├── data/
│   ├── sample_documents/
│   │   ├── sample1.txt
│   │   ├── sample2.md
│   │   └── sample3.pdf
│   └── sample_images/
│       ├── car.jpg
│       ├── cat.jpg
│       ├── mountain.jpg
│       ├── office.jpg
│       ├── 微信截图.png
│       └── image_metadata.json
├── docs/
│   ├── week1/
│   ├── week2/
│   ├── week3/
│   ├── week4/
│   ├── week5/
│   ├── week6/
│   ├── week7/
│   └── week8/
├── lib/
│   ├── models/
│   │   ├── image_document.dart
│   │   ├── image_search_result.dart
│   │   └── other text models
│   ├── screens/
│   │   └── search_screen.dart
│   ├── services/
│   │   ├── image_metadata_service.dart
│   │   ├── image_search_service.dart
│   │   └── other text services
│   └── main.dart
├── test/
│   ├── image_search_service_test.dart
│   └── widget_test.dart
├── tool/
│   ├── test_image_metadata.dart
│   ├── test_image_search.dart
│   └── other pipeline tests
├── web/
├── windows/
├── analysis_options.yaml
├── pubspec.lock
├── pubspec.yaml
├── LICENSE
└── README.md
```

---

## 8. Main Source Files

### 8.1 Application Entry Point

```text
lib/main.dart
```

Responsibilities:

- Initialise Flutter
- Configure the application theme
- Launch `SearchScreen`
- Set the application title
- Remove the debug banner

### 8.2 Search Interface

```text
lib/screens/search_screen.dart
```

Responsibilities:

- Initialise text services
- Initialise image services
- Load local text documents
- Load local image metadata
- Build the text index
- Execute unified searches
- Display summary counters
- Display text results
- Display image results
- Display local thumbnails
- Handle loading and errors
- Support keyboard interaction

### 8.3 Text Models

```text
lib/models/
```

The text-related models include:

- `FileMetadata`
- `ParsedDocument`
- `SearchableDocument`
- `TextChunk`
- `EmbeddingVector`
- `SimilarityResult`

### 8.4 Image Models

```text
lib/models/image_document.dart
lib/models/image_search_result.dart
```

`ImageDocument` stores:

- Filename
- File path
- Description
- Tags
- Searchable text

`ImageSearchResult` stores:

- Image document
- Similarity score

### 8.5 Text Services

The text services include:

- `MetadataService`
- `FileParserService`
- `TextProcessingService`
- `KeywordSearchService`
- `RankedSearchService`
- `TextChunkingService`
- `SimpleEmbeddingService`
- `SimilaritySearchService`

### 8.6 Image Services

```text
lib/services/image_metadata_service.dart
lib/services/image_search_service.dart
```

`ImageMetadataService`:

- Reads `image_metadata.json`
- Validates JSON structure
- Validates supported extensions
- Checks that image files exist
- Returns `ImageDocument` objects

`ImageSearchService`:

- Normalises queries
- Tokenises metadata
- Generates term-frequency vectors
- Calculates cosine similarity
- Ranks image results
- Applies optional result limits

---

## 9. Image Metadata Format

Image metadata is stored in:

```text
data/sample_images/image_metadata.json
```

Each image entry requires:

```text
fileName
description
tags
```

Example:

```json
{
  "fileName": "cat.jpg",
  "description": "A domestic cat sitting indoors.",
  "tags": [
    "cat",
    "animal",
    "pet",
    "indoor",
    "feline"
  ]
}
```

The value of `fileName` must exactly match the physical image filename.

The system searches:

```text
description
+
tags
```

Incorrect or incomplete metadata can reduce image-search quality.

---

## 10. System Requirements

The final validated environment is Microsoft Windows.

Required software:

```text
Flutter SDK
Dart SDK
Git
Android Studio or Visual Studio Code
Visual Studio with Desktop development with C++
```

The Windows toolchain should include:

```text
MSVC build tools
C++ CMake tools for Windows
Windows SDK
```

Verify the environment using:

```bash
flutter doctor -v
```

A correctly configured environment should not report a blocking Windows desktop toolchain error.

---

## 11. Installation

Clone the repository:

```bash
git clone https://github.com/3124999845hmx-debug/offline-multimodal-local-retrieval.git
```

Open the project directory:

```bash
cd offline-multimodal-local-retrieval
```

Install Flutter dependencies:

```bash
flutter pub get
```

Check the environment:

```bash
flutter doctor -v
```

---

## 12. Running the Windows Application

Run:

```bash
flutter run -d windows
```

A successful build should display output similar to:

```text
Launching lib\main.dart on Windows in debug mode...
Building Windows application...
Built build\windows\x64\runner\Debug\offline_multimodal_retrieval.exe
Syncing files to device Windows...
```

The debug executable is generated under:

```text
build/windows/x64/runner/Debug/
```

To stop the running application from the terminal, press:

```text
q
```

---

## 13. Preparing Local Text Documents

Place supported text files in:

```text
data/sample_documents
```

Supported text extensions are:

```text
.txt
.md
```

Example TXT content:

```text
This document explains local metadata extraction and offline retrieval.
```

Example Markdown content:

```markdown
# Local Retrieval

This document explains text chunking and cosine-similarity search.
```

After adding or editing a file, restart the application or press Reload.

---

## 14. Preparing Local Images

Place supported image files in:

```text
data/sample_images
```

Supported image extensions are:

```text
.jpg
.jpeg
.png
```

Every image must also have a matching entry in:

```text
data/sample_images/image_metadata.json
```

After adding, removing, renaming, or editing images or metadata, restart the application or press Reload.

---

## 15. Using the Application

### 15.1 Start the Application

Run:

```bash
flutter run -d windows
```

During startup, the interface displays:

```text
Loading and indexing local documents and images...
```

The current sample-data summary is:

```text
Documents: 2
Text chunks: 2
Vocabulary: 17
Text vectors: 2
Images: 5
```

### 15.2 Enter a Query

Example queries:

```text
metadata extraction
pet
vehicle road
office computer
```

Then either:

- Click `Search`, or
- Press Enter

### 15.3 Review Text Results

Text results display:

- Ranking number
- Source filename
- Chunk index
- Cosine-similarity score
- Text preview
- Local source path

### 15.4 Review Image Results

Image results display:

- Ranking number
- Local thumbnail
- Image filename
- Description
- Tags
- Cosine-similarity score
- Local source path

### 15.5 Clear a Search

Click:

```text
Clear
```

This removes:

- Current query
- Current text results
- Current image results
- Validation messages

### 15.6 Reload Local Content

Click the Reload button.

Reload performs:

```text
Rescan local text files
→ Reparse supported documents
→ Rebuild text chunks
→ Rebuild vocabulary
→ Regenerate text vectors
→ Reload image metadata
→ Revalidate image files
```

---

## 16. Example Queries

### 16.1 Text Query

```text
metadata extraction
```

Expected results:

```text
sample1.txt
sample2.md
```

### 16.2 Markdown Query

```text
markdown document
```

Expected result:

```text
sample2.md
```

### 16.3 Cat Image Query

```text
pet
```

Expected result:

```text
cat.jpg
```

### 16.4 Car Image Query

```text
vehicle road
```

Expected result:

```text
car.jpg
```

### 16.5 Mountain Image Query

```text
mountain nature
```

Expected result:

```text
mountain.jpg
```

### 16.6 Office Image Query

```text
office computer
```

Expected result:

```text
office.jpg
```

### 16.7 Screenshot Query

```text
video website gaming
```

Expected result:

```text
微信截图.png
```

### 16.8 Empty Query

Pressing Search with an empty field displays:

```text
Please enter a search query.
```

### 16.9 Unrelated Query

An unrelated query displays:

```text
No similar content found
```

---

## 17. Similarity Model

The current application uses normalised term-frequency vectors.

For each vocabulary term:

```text
Term frequency =
Number of occurrences
÷
Total number of tokens
```

The query vector and indexed-content vectors use the same vocabulary for each comparison.

Similarity is calculated using cosine similarity:

```text
Cosine similarity =
Dot product
÷
Product of vector magnitudes
```

The current non-negative vectors normally produce scores between:

```text
0.0 and 1.0
```

A higher score indicates stronger vocabulary overlap.

The score is not a probability.

---

## 18. Testing

### 18.1 Static Analysis

Run:

```bash
flutter analyze
```

The final recorded state was:

```text
0 errors
0 warnings
139 information-level notices
```

The main notice categories were:

```text
avoid_print
avoid_relative_lib_imports
```

These notices do not prevent compilation or execution.

### 18.2 Automated Tests

Run:

```bash
flutter test
```

The final result was:

```text
00:09 +14: All tests passed!
```

The final test breakdown was:

```text
Image metadata tests: 2
Image retrieval tests: 9
Flutter widget tests: 3

Total automated tests: 14
Passed: 14
Failed: 0
Pass rate: 100%
```

### 18.3 Image Command-Line Tests

Run:

```bash
dart run tool/test_image_metadata.dart
dart run tool/test_image_search.dart
```

The image metadata test validates that five supported image documents are loaded.

The image search test validates planned image queries and unrelated-query handling.

### 18.4 Earlier Pipeline Tests

Earlier command-line scripts under:

```text
tool/
```

test:

- File metadata extraction
- File parsing
- Keyword search
- Ranked search
- Text similarity search

---

## 19. Final Validation Status

| Area | Status |
|---|---|
| Flutter environment | Passed |
| Windows toolchain | Passed |
| Dependency resolution | Passed |
| Static analysis | Passed with information notices |
| Image metadata tests | Passed |
| Image retrieval tests | Passed |
| Widget tests | Passed |
| Windows build | Passed |
| Windows launch | Passed |
| Text indexing | Passed |
| Image loading | Passed |
| Ranked text retrieval | Passed |
| Ranked image retrieval | Passed |
| Image thumbnails | Passed |
| Empty-query validation | Passed |
| Empty-result handling | Passed |
| Clear control | Passed |
| Reload control | Passed |
| Enter-key search | Passed |
| Unsupported-file handling | Passed |

Overall result:

```text
PASS
```

---

## 20. Documentation

The project contains weekly and final documentation under:

```text
docs/
```

Important final files include:

```text
docs/week8/Week8_Progress_Report.md
docs/week8/Final_Test_Report.md
docs/week8/System_Architecture.md
docs/week8/User_Guide.md
docs/week8/Personal_Summary_Report.md
```

Earlier weekly documentation remains under:

```text
docs/week1
docs/week2
docs/week3
docs/week4
docs/week5
docs/week6
docs/week7
```

---

## 21. Accessibility

The application includes initial accessibility support through Flutter semantics.

Current support includes:

- Search-field semantic label
- Search-button semantic label
- Clear-button semantic label
- Reload-button semantic label
- Pipeline-summary semantic descriptions
- Text-result semantic descriptions
- Image-result semantic descriptions
- Keyboard Enter search
- Tooltips
- Live-region messages
- Automatic input focus

The current prototype has not undergone formal WCAG certification.

---

## 22. Privacy and Offline Behaviour

The core retrieval workflow operates locally.

The application:

- Reads local text files
- Reads local image files
- Reads local image metadata
- Processes content locally
- Builds vectors locally
- Calculates similarity locally
- Stores index data in memory
- Does not upload document contents
- Does not upload image contents
- Does not require a cloud search service
- Does not require a remote vector database

Internet access may still be needed for:

- Flutter dependency installation
- Dart package downloads
- GitHub version control

The retrieval workflow itself is local.

---

## 23. Windows and Web Behaviour

The validated target is:

```text
Windows desktop
```

The application uses:

```dart
dart:io
```

for local file-system access.

The same local-folder workflow is not supported in Flutter Web without architectural changes.

For final testing and demonstration, use:

```bash
flutter run -d windows
```

---

## 24. Known Limitations

The current prototype does not yet support:

- PDF content extraction
- Word document parsing
- PowerPoint parsing
- OCR
- Direct image-pixel understanding
- CLIP or MobileCLIP
- Image-to-image retrieval
- Neural semantic text embeddings
- Persistent vector storage
- Incremental indexing
- Background indexing
- User-selected folders
- Opening source files
- Search history
- Production logging
- Automated continuous integration
- Formal accessibility certification
- Windows installer packaging
- Large-scale performance validation
- Fully supported web retrieval

The current image branch depends on manually prepared descriptions and tags.

Incorrect or incomplete metadata can reduce retrieval accuracy.

---

## 25. Future Development

Potential future improvements include:

- Add PDF parsing.
- Add Word and PowerPoint parsing.
- Add OCR.
- Add neural text embeddings.
- Add CLIP or MobileCLIP.
- Add direct image-pixel analysis.
- Add image-to-image retrieval.
- Add persistent local vector storage.
- Add hybrid keyword and semantic search.
- Add a graphical folder picker.
- Add file-change monitoring.
- Add incremental indexing.
- Add source-file opening.
- Add search history.
- Add metadata filters.
- Add result-type filters.
- Add automated CI workflows.
- Replace debug `print()` calls with structured logging.
- Package a Windows installer.

---

## 26. Open-Source Status

The project is distributed under the MIT License.

The repository root contains:

```text
LICENSE
```

The licence defines the conditions under which the project may be used, modified, and redistributed.

---

## 27. Current Project Status

The final project status is:

```text
Working Windows local retrieval prototype
Text retrieval completed
Metadata-based image retrieval completed
Five local images validated
Fourteen automated tests passing
Final documentation updated
Ready for final GitHub commit and push
```

---

## 28. Summary

The Offline Multimodal Local Retrieval System is a functional Flutter Windows desktop prototype.

It supports:

```text
TXT and Markdown text retrieval
+
JPG, JPEG, and PNG metadata-based image retrieval
```

The image capability should be described accurately as:

> Metadata-based text-to-image retrieval using local image descriptions and tags.

The final implementation provides a stable foundation for future:

- PDF and Office parsing
- OCR
- Neural text embeddings
- Direct image understanding
- Persistent vector storage
- Larger-scale multimodal retrieval
