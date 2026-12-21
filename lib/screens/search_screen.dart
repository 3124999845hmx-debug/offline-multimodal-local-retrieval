import 'dart:io';
import 'visual_library_screen.dart';

import 'package:flutter/foundation.dart' show compute, listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/text_search_index.dart';
import '../models/image_document.dart';
import '../models/image_search_result.dart';
import '../models/similarity_result.dart';
import '../models/parsed_document.dart';
import '../services/file_parser_service.dart';
import '../services/document_name_search.dart';
import '../services/document_semantic_search.dart';
import '../services/result_access.dart';
import '../services/image_metadata_service.dart';
import '../services/image_search_service.dart';
import '../services/visual_library_service.dart';
import '../services/simple_embedding_service.dart';
import '../services/similarity_search_service.dart';
import '../services/text_chunking_service.dart';
import '../services/text_processing_service.dart';

TextSearchIndex _indexDocuments(List<ParsedDocument> documents) {
  final searchable = TextProcessingService().convertToSearchableDocuments(documents);
  final chunks = TextChunkingService().chunkDocuments(searchable, chunkSize: 40);
  return TextSearchIndex.build(chunks, SimpleEmbeddingService());
}

/// Search local document names, text, and images, with optional BERT results.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key, this.visualService, this.semanticService, this.fileParser});
  final VisualLibraryService? visualService;
  final DocumentSemanticSearch? semanticService;
  final FileParserService? fileParser;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  late final _visualService = widget.visualService ?? VisualLibraryService();
  late final _semanticService = widget.semanticService ?? DocumentSemanticSearch();
  bool _useSemantic = false;
  static const String _sampleDocumentDirectoryPath =
      'data/sample_documents';

  static const String _sampleImageDirectoryPath =
      'data/sample_images';

  final TextEditingController _searchController =
  TextEditingController();

  final FocusNode _searchFocusNode = FocusNode();

  late final _fileParserService = widget.fileParser ?? FileParserService();

  final SimpleEmbeddingService _embeddingService =
  SimpleEmbeddingService();

  final ImageMetadataService _imageMetadataService =
  const ImageMetadataService();

  final ImageSearchService _imageSearchService =
  const ImageSearchService();

  late final SimilaritySearchService _similaritySearchService;

  TextSearchIndex _textIndex = _indexDocuments([]);

  List<SimilarityResult> _textSearchResults =
  <SimilarityResult>[];

  List<ImageDocument> _imageDocuments =
  <ImageDocument>[];

  List<ImageSearchResult> _imageSearchResults =
  <ImageSearchResult>[];

  bool _isInitialising = true;
  DocumentNameSearch? _documentNames;
  List<File> _nameHits = [];
  String _loadingMessage = 'Loading and indexing local documents and images...';
  List<ParsedDocument>? _indexedDocuments;

  void _showProgress(String message) {
    if (mounted) setState(() => _loadingMessage = message);
  }
  bool _isSearching = false;
  int _visibleNames = 20;
  int _visibleDocuments = 10;
  bool _hasSearched = false;

  String? _initialisationError;
  String? _searchError;
  String _documentDirectory = _sampleDocumentDirectoryPath;
  bool get _usesSelectedFolder => _documentDirectory != _sampleDocumentDirectoryPath;
  int _indexedImageCount = 0;
  List<String> _skippedDocuments = [];
  bool _choosingDirectory = false;

  int _parsedDocumentCount = 0;
  int _textChunkCount = 0;
  int _vocabularySize = 0;

  @override
  void initState() {
    super.initState();

    _similaritySearchService = SimilaritySearchService(
      embeddingService: _embeddingService,
    );
    _semanticService.onProgress = (progress) {
      if (mounted && _useSemantic) setState(() => _indexProgress = progress);
    };

    _initialiseRetrievalPipeline();
  }

  @override
  void dispose() {
    _semanticService.onProgress = null;
    _semanticService.cancelIndexing();
    _semanticService.worker.close();
    _visualService.close();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  /// Loads and indexes both local text documents and image metadata.
  Future<void> _chooseDocumentDirectory() async {
    if (_choosingDirectory || _isInitialising) return;
    setState(() => _choosingDirectory = true);
    try {
      final directory = await _fileParserService.chooseDirectory();
      if (mounted && directory.isNotEmpty) {
        _documentDirectory = directory;
        await _initialiseRetrievalPipeline();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('无法选择文档文件夹：$error')),
        );
      }
    } finally {
      if (mounted) setState(() => _choosingDirectory = false);
    }
  }

  Future<void> _initialiseRetrievalPipeline() async {
    setState(() {
      _invalidateSearch();
      _isInitialising = true;
      _loadingMessage = _usesSelectedFolder ? '正在检查图库并更新图片索引…' : 'Loading and indexing local documents and images...';
      _initialisationError = null;
      _searchError = null;
    });

    try {
      // Load image metadata and verify that the image files exist.
      final imageDocuments = _usesSelectedFolder ? <ImageDocument>[] :
          await _imageMetadataService.loadImageDocuments(
        imageDirectoryPath: _sampleImageDirectoryPath,
      );

      final skipped = <String>[];
      var imageCount = imageDocuments.length;
      if (_usesSelectedFolder) {
        try {
          await _visualTail;
          if (!mounted) return;
          final index = await _visualService.request('indexHomeFolder', {'directory': _documentDirectory});
          imageCount = index['count'] as int;
          skipped.addAll((index['failures'] as List).cast<String>());
        } catch (error) {
          skipped.add('图片索引未完成 · $error');
        }
      }
      if (_usesSelectedFolder) _showProgress('正在扫描文档目录…');
      final documentFiles = <File>[];
      final parsedDocuments =
      await _fileParserService.parseDocumentsFromDirectory(
        _documentDirectory,
        recursive: _documentDirectory != _sampleDocumentDirectoryPath,
          includeImageText: _usesSelectedFolder,
        onSkipped: (name, reason) => skipped.add('$name · $reason'),
        onDocumentFile: _usesSelectedFolder ? documentFiles.add : null,
        onProgress: _usesSelectedFolder ? (done, total, name) =>
            _showProgress('文档已检查 $done / $total · $name') : null,
      );

      var textIndex = _textIndex;
      if (!listEquals(_indexedDocuments, parsedDocuments)) {
        if (_usesSelectedFolder) {
          _showProgress('正在为 ${parsedDocuments.length} 份文档建立文本索引…');
        }
        textIndex = _usesSelectedFolder
            ? await compute(_indexDocuments, parsedDocuments)
            : _indexDocuments(parsedDocuments);
      }

      if (!mounted) {
        return;
      }

      setState(() {
        _textIndex = textIndex;
        _documentNames = _usesSelectedFolder ? DocumentNameSearch(Directory(_documentDirectory), documentFiles,
            parsedText: {for (final d in parsedDocuments) d.filePath: d.content}) : null;
        _nameHits = [];
        _indexedDocuments = parsedDocuments;
        _imageDocuments = imageDocuments;
        _indexedImageCount = imageCount;

        _parsedDocumentCount = parsedDocuments.length;
        _skippedDocuments = skipped;
        _textChunkCount = textIndex.length;
        _vocabularySize = textIndex.vocabularySize;

        _textSearchResults = <SimilarityResult>[];
        _imageSearchResults = <ImageSearchResult>[];

        _hasSearched = false;
        _isInitialising = false;
      });

      _searchFocusNode.requestFocus();
    } catch (error) {
      if (!mounted) {
        return;
      }

      setState(() {
        _isInitialising = false;
        _initialisationError =
        'Failed to initialise the retrieval pipeline.\n$error';
      });
    }
  }

  // Only the latest query may publish results. The image worker accepts
  // one request at a time, independently of the BERT worker.
  int _revision = 0;
  Future<void> _visualTail = Future.value();
  IndexProgress? _indexProgress;
  bool _waitingForSemantic = false;

  void _invalidateSearch() {
    _revision++;
    _semanticService.cancelIndexing();
    _indexProgress = null;
    _waitingForSemantic = false;
    _isSearching = false;
    _hasSearched = false;
    _nameHits = [];
    _textSearchResults = [];
    _imageSearchResults = [];
    _searchError = null;
  }

  Future<void> _runSearch() async {
    if (_isInitialising || _choosingDirectory) return;
    final query = _searchController.text.trim();
    if (query.isEmpty) {
      setState(() {
        _invalidateSearch();
        _searchError = 'Please enter a search query.';
      });
      _searchFocusNode.requestFocus();
      return;
    }

    final revision = ++_revision;
    bool current() => mounted && revision == _revision;
    final semantic = _useSemantic;
    final selected = _usesSelectedFolder;
    final directory = _documentDirectory;
    final documentRoot = Directory(directory);
    final index = _textIndex;
    setState(() {
      _isSearching = true;
      _waitingForSemantic = semantic;
      _hasSearched = true;
      _nameHits = [];
      _textSearchResults = [];
      _imageSearchResults = [];
      _visibleNames = 20;
      _visibleDocuments = 10;
      _searchError = null;
    });

    try {
      final nameHits = _documentNames?.search(query, limit: null) ?? <File>[];
      var textResults = _similaritySearchService.searchIndex(
        query: query,
        index: index,
        limit: selected ? null : 10,
      );

      Future<void> showDocuments() async {
        final readable = <String>{};
        for (final path in {
          for (final hit in textResults) hit.sourceFilePath,
          for (final file in nameHits) file.path,
        }) {
          if (!current()) return;
          if (await canReadResult(File(path), root: documentRoot)) readable.add(path);
        }
        if (!current()) return;
        setState(() {
          _textSearchResults = textResults.where((hit) => readable.contains(hit.sourceFilePath)).toList();
          _nameHits = nameHits.where((file) => readable.contains(file.path)).toList();
        });
      }

      String? visualError;
      String? semanticError;
      void showErrors() {
        final errors = [?semanticError, ?visualError];
        _searchError = errors.isEmpty ? null : errors.join('\n');
      }

      Future<void> searchImages() async {
        if (!current()) return;
        final imageResults = _imageSearchService.search(
          query: query,
          imageDocuments: _imageDocuments,
          minimumScore: 0.0,
          limit: 10,
        );

        var combinedImages = imageResults;
        if (Platform.isWindows) {
          try {
            final hits = await _visualService.homeHits(query,
                directory: _usesSelectedFolder ? _documentDirectory : null);
            if (!current()) return;
            String pathKey(String path) => File(path).absolute.uri.normalizePath().toFilePath().toLowerCase();
            final known = {for (final doc in _imageDocuments) pathKey(doc.filePath): doc};
            final merged = <String, ImageSearchResult>{};
            for (final hit in hits) {
              final path = hit['path'] as String;
              final key = pathKey(path);
              merged[key] = ImageSearchResult(
                imageDocument: known[key] ?? ImageDocument(
                  fileName: File(path).uri.pathSegments.last,
                  filePath: path, description: hit['named'] == true ? '图片名称或目录匹配' : '视觉图库匹配', tags: const [],
                ),
                similarityScore: (hit['score'] as num).toDouble(),
              );
            }
            for (final hit in imageResults) {
              merged.putIfAbsent(pathKey(hit.filePath), () => hit);
            }
            combinedImages = merged.values.toList();
          } catch (error) {
            visualError = '视觉图库暂不可用，已搜索文档和图片标签。\n$error';
          }
        }
        final readableImages = <ImageSearchResult>[];
        for (final hit in combinedImages) {
          if (!current()) return;
          if (await canReadResult(File(hit.filePath), root: _usesSelectedFolder ? documentRoot : null)) {
            readableImages.add(hit);
          }
        }
        if (!current()) return;
        setState(() {
          _imageSearchResults = readableImages;
          showErrors();
        });
      }

      Future<void> searchDocuments() async {
        if (semantic) {
          try {
            textResults = await _semanticService.expand(query, directory, index, textResults);
          } catch (error) {
            semanticError = '文档语义扩展暂不可用，已完成关键词搜索。$error';
          }
        }
        if (!current()) return;
        if (semantic || !selected) await showDocuments();
        if (!current()) return;
        setState(() {
          _waitingForSemantic = false;
          showErrors();
        });
      }

      if (selected) await showDocuments();
      if (!current()) return;
      _visualTail = _visualTail.then((_) => searchImages()).catchError((Object error) {
        if (!current()) return;
        visualError = '图片检索未完成。$error';
        setState(showErrors);
      });
      await Future.wait([_visualTail, searchDocuments()]);
    } catch (error) {
      if (current()) setState(() => _searchError = 'Search failed.\n$error');
    } finally {
      if (current()) {
        setState(() {
          _waitingForSemantic = false;
          _isSearching = false;
        });
      }
    }
  }

  void _clearSearch() {
    _searchController.clear();
    setState(_invalidateSearch);
    _searchFocusNode.requestFocus();
  }

  void _setSemantic(bool enabled) {
    setState(() {
      _useSemantic = enabled;
      if (!enabled) {
        _semanticService.cancelIndexing();
        _indexProgress = null;
        if (_searchController.text.trim().isEmpty) _invalidateSearch();
      }
    });
    if (_searchController.text.trim().isNotEmpty) _runSearch();
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(
          LogicalKeyboardKey.enter,
        ): _SearchIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _SearchIntent: CallbackAction<_SearchIntent>(
            onInvoke: (_) {
              _runSearch();
              return null;
            },
          ),
        },
        child: Scaffold(
          appBar: AppBar(
            title: const Text(
              'Offline Multimodal Local Retrieval',
            ),
            actions: [
              if (Platform.isWindows)
                TextButton.icon(
                  icon: const Icon(Icons.folder_open),
                  label: const Text('选择搜索文件夹'),
                  onPressed: _isInitialising || _choosingDirectory
                      ? null : _chooseDocumentDirectory,
                ),
              if (Platform.isWindows)
                TextButton.icon(
                  icon: const Icon(Icons.image_search),
                  label: const Text('视觉图库'),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => const VisualLibraryScreen(),
                  )),
                ),
              Semantics(
                button: true,
                label: 'Reload local documents and images',
                child: IconButton(
                  tooltip:
                  'Reload local documents and images',
                  onPressed: _isInitialising || _choosingDirectory
                      ? null
                      : _initialiseRetrievalPipeline,
                  icon: const Icon(Icons.refresh),
                ),
              ),
            ],
          ),
          body: SafeArea(
            child: _buildBody(),
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_isInitialising) {
      return _buildInitialisingState();
    }

    if (_initialisationError != null) {
      return _buildInitialisationError();
    }

    return Column(
      children: [
        _buildSearchSection(),
        const Divider(height: 1),
        Expanded(
          child: _buildResultsSection(),
        ),
      ],
    );
  }

  Widget _buildInitialisingState() {
    return Center(
      child: Semantics(
        liveRegion: true,
        label:
        _loadingMessage,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(
              _loadingMessage,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInitialisationError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Semantics(
          liveRegion: true,
          label: 'Retrieval pipeline initialisation failed',
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline,
                size: 56,
              ),
              const SizedBox(height: 16),
              const Text(
                'Unable to load local content',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              Text(
                _initialisationError ??
                    'Unknown initialisation error.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _initialiseRetrievalPipeline,
                icon: const Icon(Icons.refresh),
                label: const Text('Try Again'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchSection() {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Search local content',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            Platform.isWindows ? '搜索本地文档、图片标签和视觉图库中的画面内容。' :
                'Enter keywords to search indexed text chunks and image metadata.',
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Semantics(
                  textField: true,
                  label: 'Local content search query',
                  hint:
                  'Enter metadata extraction or animal pet',
                  child: TextField(
                    controller: _searchController,
                    focusNode: _searchFocusNode,
                    textInputAction:
                    TextInputAction.search,
                    onSubmitted: (_) => _runSearch(),
                    decoration: const InputDecoration(
                      labelText: 'Search query',
                      hintText:
                      'Example: metadata extraction or animal pet',
                      prefixIcon: Icon(Icons.search),
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Semantics(
                button: true,
                label: 'Search indexed local content',
                child: FilledButton.icon(
                  onPressed: _choosingDirectory ? null : _runSearch,
                  icon: _isSearching
                      ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                    ),
                  )
                      : const Icon(Icons.search),
                  label: const Text('Search'),
                ),
              ),
              const SizedBox(width: 8),
              Semantics(
                button: true,
                label: 'Clear search query and results',
                child: OutlinedButton.icon(
                  onPressed: _clearSearch,
                  icon: const Icon(Icons.clear),
                  label: const Text('Clear'),
                ),
              ),
            ],
          ),
          if (_searchError != null) ...[
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: Text(
                _searchError!,
                style: TextStyle(
                  color:
                  Theme.of(context).colorScheme.error,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          _buildPipelineSummary(),
          if (Platform.isWindows) _buildSemanticControls(),
          Text(_usesSelectedFolder ? '搜索范围（文档和图片） · $_documentDirectory'
              : '文档范围 · 项目示例文档　图片范围 · 示例标签和当前视觉图库',
              maxLines: 2, overflow: TextOverflow.ellipsis),
          if (_skippedDocuments.isNotEmpty)
            TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('索引提示'),
                  content: SingleChildScrollView(child: Text(_skippedDocuments.join('\n'))),
                  actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
                ),
              ),
              child: Text('查看索引提示（${_skippedDocuments.length}）'),
            ),
        ],
      ),
    );
  }

  Widget _buildSemanticControls() {
    final progress = _indexProgress;
    final paused = _semanticService.paused;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      children: [
        FilterChip(
          label: const Text('文档语义扩展'),
          tooltip: '首次搜索在本机建立 BERT 索引，期间可继续搜索文件名和正文',
          selected: _useSemantic,
          onSelected: _choosingDirectory ? null : _setSemantic,
        ),
        if (progress != null) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              '${paused ? '语义索引暂停中' : '后台建立语义索引'} · '
              '${progress.completed} / ${progress.total} 个片段就绪',
            ),
          ),
          TextButton(
            onPressed: () => setState(paused ? _semanticService.resume : _semanticService.pause),
            child: Text(paused ? '继续建库' : '暂停建库'),
          ),
          TextButton(
            onPressed: () => _setSemantic(false),
            child: const Text('取消建库'),
          ),
        ] else if (_waitingForSemantic)
          const Text('正在检查语义索引，可继续搜索'),
      ],
    );
  }

  Widget _buildPipelineSummary() {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        _buildSummaryChip(
          icon: Icons.description_outlined,
          label: 'Documents',
          value: _parsedDocumentCount.toString(),
        ),
        _buildSummaryChip(
          icon: Icons.segment,
          label: 'Text chunks',
          value: _textChunkCount.toString(),
        ),
        _buildSummaryChip(
          icon: Icons.data_array,
          label: 'Vocabulary',
          value: _vocabularySize.toString(),
        ),
        _buildSummaryChip(
          icon: Icons.hub_outlined,
          label: 'Text vectors',
          value: _textIndex.length.toString(),
        ),
        _buildSummaryChip(
          icon: Icons.image_outlined,
          label: 'Images',
          value: _indexedImageCount.toString(),
        ),
      ],
    );
  }

  Widget _buildSummaryChip({
    required IconData icon,
    required String label,
    required String value,
  }) {
    return Semantics(
      label: '$label: $value',
      child: Chip(
        avatar: Icon(
          icon,
          size: 18,
        ),
        label: Text(
          '$label: $value',
        ),
      ),
    );
  }

  Widget _buildResultsSection() {
    if (_isSearching && _hasSearched && _nameHits.isEmpty &&
        _textSearchResults.isEmpty && _imageSearchResults.isEmpty) {
      return Center(
        child: Semantics(
          liveRegion: true,
          label: 'Searching local content',
          child: const CircularProgressIndicator(),
        ),
      );
    }

    if (!_hasSearched) {
      return _buildWelcomeState();
    }

    if (_nameHits.isEmpty && _textSearchResults.isEmpty &&
        _imageSearchResults.isEmpty) {
      return _buildEmptyResultState();
    }

    return _buildCombinedResults();
  }

  Widget _buildWelcomeState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Semantics(
          label:
          'Search is ready. Enter a query to retrieve local text and images.',
          child: const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.manage_search,
                size: 72,
              ),
              SizedBox(height: 16),
              Text(
                'Ready to search',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              SizedBox(height: 8),
              Text(
                'Enter a query above to find relevant local text chunks and images.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyResultState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Semantics(
          liveRegion: true,
          label: 'No similar local content found',
          child: const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.search_off,
                size: 72,
              ),
              SizedBox(height: 16),
              Text(
                'No similar content found',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              SizedBox(height: 8),
              Text(
                'Try another keyword that appears in the documents, image descriptions, or image tags.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCombinedResults() {
    final byFile = <String, List<SimilarityResult>>{};
    for (final hit in _textSearchResults) {
      byFile.putIfAbsent(hit.sourceFilePath, () => []).add(hit);
    }
    final documents = byFile.values.take(_visibleDocuments).toList();
    return Semantics(
      liveRegion: true,
      label:
      '${_nameHits.length} name matches, ${byFile.length} documents and '
          '${_imageSearchResults.length} image results found',
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (_nameHits.isNotEmpty) ...[
            _buildSectionHeader(icon: Icons.folder_outlined, title: '文件名或目录匹配', count: _nameHits.length),
            for (final file in _nameHits.take(_visibleNames))
              ListTile(title: Text(file.uri.pathSegments.last), subtitle: Text(file.path)),
            if (_nameHits.length > _visibleNames)
              TextButton(onPressed: () => setState(() => _visibleNames += 20),
                child: Text('显示更多文件名匹配（剩余 ${_nameHits.length - _visibleNames}）')),
            const SizedBox(height: 16),
          ],
          if (_textSearchResults.isNotEmpty) ...[
            _buildSectionHeader(
              icon: Icons.description_outlined,
              title: _usesSelectedFolder ? '正文匹配文件' : 'Text results',
              count: byFile.length,
            ),
            const SizedBox(height: 12),
            for (var index = 0; index < documents.length; index++) ...[
              _buildTextResultCard(
                result: documents[index].first,
                ranking: index + 1,
              ),
              if (documents[index].length > 1)
                ExpansionTile(
                  key: ValueKey(documents[index].first.sourceFilePath),
                  title: Text('查看同一文件的其他 ${documents[index].length - 1} 处匹配'),
                  children: [
                    for (final hit in documents[index].skip(1))
                      ListTile(
                        title: Text(hit.preview),
                        subtitle: Text(hit.embeddingVector.chunk.location ?? 'Chunk ${hit.chunkIndex}'),
                      ),
                  ],
                ),
              const SizedBox(height: 12),
            ],
            if (byFile.length > _visibleDocuments)
              TextButton(onPressed: () => setState(() => _visibleDocuments += 10),
                child: Text('显示更多正文匹配（剩余 ${byFile.length - _visibleDocuments} 份）')),
          ],
          if (_textSearchResults.isNotEmpty &&
              _imageSearchResults.isNotEmpty)
            const SizedBox(height: 28),
          if (_imageSearchResults.isNotEmpty) ...[
            _buildSectionHeader(
              icon: Icons.image_outlined,
              title: 'Image results',
              count: _imageSearchResults.length,
            ),
            const SizedBox(height: 12),
            for (
            var index = 0;
            index < _imageSearchResults.length;
            index++
            ) ...[
              _buildImageResultCard(
                result: _imageSearchResults[index],
                ranking: index + 1,
              ),
              if (index <
                  _imageSearchResults.length - 1)
                const SizedBox(height: 12),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildSectionHeader({
    required IconData icon,
    required String title,
    required int count,
  }) {
    return Row(
      children: [
        Icon(icon),
        const SizedBox(width: 8),
        Text(
          '$title ($count)',
          style: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  Widget _buildTextResultCard({
    required SimilarityResult result,
    required int ranking,
  }) {
    final formattedScore =
    result.similarityScore.toStringAsFixed(4);

    return Semantics(
      container: true,
      label:
      'Text result $ranking. '
          'File ${result.sourceFileName}. '
          'Chunk ${result.chunkIndex}. '
          'Similarity score $formattedScore. '
          '${result.preview}',
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment:
            CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment:
                CrossAxisAlignment.start,
                children: [
                  CircleAvatar(
                    child: Text(
                      ranking.toString(),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment:
                      CrossAxisAlignment.start,
                      children: [
                        Text(
                          result.sourceFileName,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight:
                            FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          [if (result.semantic) '语义相似', result.embeddingVector.chunk.location ?? 'Chunk ${result.chunkIndex}'].join(' · '),
                        ),
                      ],
                    ),
                  ),
                  Tooltip(
                    message:
                    'Cosine similarity score',
                    child: Chip(
                      avatar: const Icon(
                        Icons.analytics_outlined,
                        size: 18,
                      ),
                      label: Text(formattedScore),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                result.preview,
                style: const TextStyle(
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 12),
              SelectableText(
                result.sourceFilePath,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildImageResultCard({
    required ImageSearchResult result,
    required int ranking,
  }) {
    final formattedScore =
    result.similarityScore.toStringAsFixed(4);

    final imageFile = File(
      result.filePath,
    );

    return Semantics(
      container: true,
      label:
      'Image result $ranking. '
          'File ${result.fileName}. '
          'Similarity score $formattedScore. '
          '${result.description}',
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final useVerticalLayout =
                  constraints.maxWidth < 650;

              final imagePreview =
              _buildImagePreview(
                imageFile,
              );

              final information =
              _buildImageInformation(
                result: result,
                ranking: ranking,
                formattedScore: formattedScore,
              );

              if (useVerticalLayout) {
                return Column(
                  crossAxisAlignment:
                  CrossAxisAlignment.start,
                  children: [
                    imagePreview,
                    const SizedBox(height: 16),
                    information,
                  ],
                );
              }

              return Row(
                crossAxisAlignment:
                CrossAxisAlignment.start,
                children: [
                  imagePreview,
                  const SizedBox(width: 18),
                  Expanded(
                    child: information,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildImagePreview(
      File imageFile,
      ) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: 180,
        height: 120,
        child: Image.file(
          imageFile,
          fit: BoxFit.cover,
          errorBuilder: (
              context,
              error,
              stackTrace,
              ) {
            return Container(
              color: Theme.of(context)
                  .colorScheme
                  .surfaceContainerHighest,
              alignment: Alignment.center,
              child: const Icon(
                Icons.broken_image_outlined,
                size: 42,
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildImageInformation({
    required ImageSearchResult result,
    required int ranking,
    required String formattedScore,
  }) {
    return Column(
      crossAxisAlignment:
      CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment:
          CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              child: Text(
                ranking.toString(),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                result.fileName,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            Tooltip(
              message: 'Cosine similarity score',
              child: Chip(
                avatar: const Icon(
                  Icons.analytics_outlined,
                  size: 18,
                ),
                label: Text(
                  formattedScore,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          result.description,
          style: const TextStyle(
            height: 1.5,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: result.tags.map(
                (tag) {
              return Chip(
                visualDensity:
                VisualDensity.compact,
                label: Text(tag),
              );
            },
          ).toList(),
        ),
        const SizedBox(height: 12),
        SelectableText(
          result.filePath,
          style: Theme.of(context)
              .textTheme
              .bodySmall,
        ),
      ],
    );
  }
}

/// Intent used by the keyboard Enter shortcut.
class _SearchIntent extends Intent {
  const _SearchIntent();
}
