import 'dart:io';

import 'package:flutter/material.dart';

import '../services/visual_library_service.dart';

class VisualLibraryScreen extends StatefulWidget {
  const VisualLibraryScreen({super.key, this.service});
  final VisualLibraryService? service;

  @override
  State<VisualLibraryScreen> createState() => _VisualLibraryScreenState();
}

class _VisualLibraryScreenState extends State<VisualLibraryScreen> {
  late final service = widget.service ?? VisualLibraryService();
  final query = TextEditingController();
  String root = '', notice = '', busy = '';
  int count = 0;
  bool needsRefresh = false;
  List<dynamic> hits = [];
  List<dynamic> lowHits = [];
  bool showLow = false;

  @override
  void initState() {
    super.initState();
    run('读取图库', () async => updateLibrary(await service.request('status')));
  }

  @override
  void dispose() {
    service.close();
    query.dispose();
    super.dispose();
  }

  void updateLibrary(Map<String, dynamic> result) {
    root = result['root'] as String;
    count = result['count'] as int;
    needsRefresh = result['needs_refresh'] == true;
    if (needsRefresh) {
      notice = '图库索引使用旧模型。点击「刷新索引」以使用当前模型重新编码。';
    }
    hits = [];
    lowHits = [];
    showLow = false;
  }

  Future<void> run(String label, Future<void> Function() task) async {
    if (busy.isNotEmpty) return;
    setState(() {
      busy = label;
      notice = '';
    });
    try {
      await task();
    } catch (error) {
      notice = '操作失败：$error';
    } finally {
      if (mounted) setState(() => busy = '');
    }
  }

  Future<void> refresh(bool choose) => run('读取图片并更新索引', () async {
    final directory = choose
        ? (await service.request('pickFolder'))['path'] as String
        : root;
    if (directory.isEmpty || !mounted) return;
    final result = await service.request('refresh', {'directory': directory});
    updateLibrary(result);
    final failures = result['failures'] as List;
    notice =
        '新建或更新 ${result['encoded']} 张，复用 ${result['reused']} 张，移除 ${result['removed']} 张。';
    if (failures.isNotEmpty) {
      notice += ' 跳过 ${failures.length} 张：${failures.first}';
    }
  });

  Future<void> search(bool byImage) => run('检索中', () async {
    final args = <String, String>{};
    if (byImage) {
      final path = (await service.request('pickPhoto'))['path'] as String;
      if (path.isEmpty || !mounted) return;
      args['photo'] = path;
    } else {
      args['query'] = query.text.trim();
      if (args['query']!.isEmpty) {
        notice = '请输入图片描述';
        hits = [];
        lowHits = [];
        showLow = false;
        return;
      }
    }
    hits = [];
    lowHits = [];
    showLow = false;
    final result = await service.request('search', args);
    hits = result['hits'] as List;
    lowHits = result['low_hits'] as List? ?? [];
    final translation = result['translation'] as String;
    notice = hits.isEmpty ? '没有明显匹配的图片' : '找到 ${hits.length} 张匹配图片';
    if (translation.isNotEmpty) notice += ' · 英文译文：$translation';
  });

  @override
  Widget build(BuildContext context) {
    final ready = busy.isEmpty;
    final visible = showLow ? [...hits, ...lowHits] : hits;
    final searchable = ready && count > 0 && !needsRefresh;
    return Scaffold(
      appBar: AppBar(title: const Text('视觉图库')),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: ready ? () => refresh(true) : null,
                  icon: const Icon(Icons.folder_open),
                  label: const Text('选择图片文件夹'),
                ),
                OutlinedButton(
                  onPressed: ready && root.isNotEmpty
                      ? () => refresh(false)
                      : null,
                  child: const Text('刷新索引'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              root.isEmpty
                  ? '选择文件夹后即可搜索其中的 JPG、JPEG 和 PNG 图片。'
                  : '$root · $count 张图片',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: query,
              enabled: searchable,
              decoration: const InputDecoration(
                labelText: '图片描述',
                hintText: '例如：桌上摆着电脑的工作空间',
              ),
              onSubmitted: (_) => search(false),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              children: [
                FilledButton(
                  onPressed: searchable ? () => search(false) : null,
                  child: const Text('按描述搜索'),
                ),
                OutlinedButton(
                  onPressed: searchable ? () => search(true) : null,
                  child: const Text('以图搜图'),
                ),
              ],
            ),
            if (!ready) const LinearProgressIndicator(),
            Semantics(liveRegion: true, child: Text(ready ? notice : busy)),
            if (lowHits.isNotEmpty && ready)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() => showLow = !showLow),
                  child: Text(showLow ? '收起低相似度图片' : '查看低相似度图片（${lowHits.length}）'),
                ),
              ),
            Expanded(
              child: ListView.builder(
                itemCount: visible.length,
                itemBuilder: (context, index) {
                  final path = visible[index]['path'] as String;
                  return ListTile(
                    leading: Image.file(
                      File(path),
                      width: 72,
                      height: 56,
                      fit: BoxFit.cover,
                      cacheWidth: 144,
                      errorBuilder: (_, _, _) => const Icon(Icons.broken_image),
                    ),
                    title: Text(File(path).uri.pathSegments.last),
                    subtitle: SelectableText(path),
                    trailing: Text(
                      (visible[index]['score'] as num).toStringAsFixed(3),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
