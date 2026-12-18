import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

const String kDefaultBaseUrl = String.fromEnvironment(
  'NEMO_BASE_URL',
  defaultValue: 'http://164.52.193.40:8000',
);

void main() => runApp(const NemoStandaloneApp());

class NemoStandaloneApp extends StatelessWidget {
  const NemoStandaloneApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NEMO',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF10A37F),
      ),
      home: const NemoHome(),
    );
  }
}

class Msg {
  final String role;
  String text;
  bool edited;
  Msg(this.role, this.text, {this.edited = false});
}

class NemoHome extends StatefulWidget {
  const NemoHome({super.key});
  @override
  State<NemoHome> createState() => _NemoHomeState();
}

class _NemoHomeState extends State<NemoHome> {
  String baseUrl = kDefaultBaseUrl;
  final input = TextEditingController();
  final scroll = ScrollController();
  final List<Msg> messages = [];
  List<String> ragFiles = [];
  bool busy = false;
  String status = 'Ready';

  Uri u(String path) => Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}$path');

  @override
  void initState() {
    super.initState();
    syncAll();
  }

  Future<void> syncAll() async {
    await Future.wait([loadHistory(), loadFiles()]);
  }

  void scrollEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scroll.hasClients) {
        scroll.jumpTo(scroll.position.maxScrollExtent);
      }
    });
  }

  String extractReply(dynamic d) {
    if (d is Map) {
      for (final k in ['reply', 'response', 'answer', 'message', 'text', 'content']) {
        if (d[k] is String && (d[k] as String).trim().isNotEmpty) return d[k];
      }
      return const JsonEncoder.withIndent('  ').convert(d);
    }
    return d?.toString() ?? '';
  }

  Future<void> loadHistory() async {
    try {
      final r = await http.get(u('/history')).timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) return;
      final decoded = jsonDecode(r.body);
      final items = decoded is List
          ? decoded
          : (decoded is Map ? (decoded['history'] ?? decoded['messages'] ?? []) : []);
      final parsed = <Msg>[];
      for (final item in items) {
        if (item is Map) {
          final role = (item['role'] ?? 'assistant').toString();
          final txt = (item['content'] ?? item['text'] ?? item['message'] ?? item['reply'] ?? '').toString();
          if (txt.isNotEmpty) parsed.add(Msg(role, txt));
        }
      }
      setState(() {
        messages
          ..clear()
          ..addAll(parsed);
        status = 'Connected';
      });
      scrollEnd();
    } catch (e) {
      setState(() => status = 'Offline: $e');
    }
  }

  Future<void> loadFiles() async {
    try {
      final r = await http.get(u('/rag/files')).timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) return;
      final d = jsonDecode(r.body);
      final list = d is List ? d : (d is Map ? (d['files'] ?? []) : []);
      setState(() {
        ragFiles = list
            .map((e) => e is Map ? (e['filename'] ?? e['name'] ?? e.toString()).toString() : e.toString())
            .toList();
      });
    } catch (_) {}
  }

  Future<void> _requestChat(String text, {int? replyAt}) async {
    setState(() {
      busy = true;
      status = 'Thinking...';
    });
    scrollEnd();
    try {
      final r = await http
          .post(u('/chat'), headers: {'Content-Type': 'application/json'}, body: jsonEncode({'message': text}))
          .timeout(const Duration(seconds: 180));
      final body = r.statusCode == 200 ? extractReply(jsonDecode(r.body)) : 'HTTP ${r.statusCode}: ${r.body}';
      setState(() {
        final replyMsg = Msg('assistant', body);
        if (replyAt != null && replyAt <= messages.length) {
          messages.insert(replyAt, replyMsg);
        } else {
          messages.add(replyMsg);
        }
        status = 'Connected';
      });
    } catch (e) {
      setState(() {
        messages.add(Msg('assistant', 'Error: $e'));
        status = 'Error';
      });
    } finally {
      setState(() => busy = false);
      scrollEnd();
    }
  }

  Future<void> sendChat() async {
    final text = input.text.trim();
    if (text.isEmpty || busy) return;
    input.clear();
    setState(() => messages.add(Msg('user', text)));
    await _requestChat(text);
  }

  void editSentMessage(int index) {
    if (busy || messages[index].role != 'user') return;
    final controller = TextEditingController(text: messages[index].text);

    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Edit sent message'),
        content: TextField(
          controller: controller,
          minLines: 2,
          maxLines: 8,
          autofocus: true,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final updated = controller.text.trim();
              Navigator.pop(context);
              if (updated.isEmpty) return;

              final nextIndex = index + 1;
              final hasReplyAfter = nextIndex < messages.length && messages[nextIndex].role == 'assistant';

              setState(() {
                messages[index].text = updated;
                messages[index].edited = true;
                if (hasReplyAfter) {
                  messages.removeAt(nextIndex);
                }
              });

              await _requestChat(updated, replyAt: nextIndex);
            },
            child: const Text('Save & resend'),
          ),
        ],
      ),
    );
  }

  Future<void> clearHistory() async {
    await http.delete(u('/history')).timeout(const Duration(seconds: 15));
    setState(() {
      messages.clear();
      status = 'History cleared';
    });
  }

  void openServerDialog() {
    final c = TextEditingController(text: baseUrl);
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('NEMO Endpoint'),
        content: TextField(controller: c, decoration: const InputDecoration(hintText: 'http://164.52.193.40:8000')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              setState(() => baseUrl = c.text.trim());
              Navigator.pop(context);
              syncAll();
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  void openFilesSheet() {
    showModalBottomSheet(
      context: context,
      builder: (_) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('RAG Files', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          if (ragFiles.isEmpty) const Text('No indexed files.'),
          for (final name in ragFiles)
            ListTile(
              title: Text(name),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline),
                onPressed: () async {
                  await http.delete(u('/rag/files/${Uri.encodeComponent(name)}'));
                  await loadFiles();
                  if (mounted) Navigator.pop(context);
                  openFilesSheet();
                },
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('NEMO'),
            Text(status, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          ],
        ),
        actions: [
          IconButton(icon: const Icon(Icons.folder_open), onPressed: openFilesSheet, tooltip: 'RAG Files'),
          IconButton(icon: const Icon(Icons.dns), onPressed: openServerDialog, tooltip: 'Server URL'),
          IconButton(icon: const Icon(Icons.delete_sweep), onPressed: busy ? null : clearHistory, tooltip: 'Clear'),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView.builder(
              controller: scroll,
              padding: const EdgeInsets.all(12),
              itemCount: messages.length,
              itemBuilder: (_, i) {
                final m = messages[i];
                final isUser = m.role == 'user';
                return Align(
                  alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
                  child: GestureDetector(
                    onLongPress: isUser ? () => editSentMessage(i) : null,
                    child: Container(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      padding: const EdgeInsets.all(12),
                      constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.84),
                      decoration: BoxDecoration(
                        color: isUser ? cs.primaryContainer : cs.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SelectableText(m.text),
                          if (isUser) ...[
                            const SizedBox(height: 4),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (m.edited)
                                  Text(
                                    'edited',
                                    style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
                                  ),
                                if (m.edited) const SizedBox(width: 6),
                                InkWell(
                                  onTap: () => editSentMessage(i),
                                  child: Icon(Icons.edit, size: 14, color: cs.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: input,
                      minLines: 1,
                      maxLines: 5,
                      decoration: InputDecoration(
                        hintText: 'Ask NEMO...',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      ),
                      onSubmitted: (_) => sendChat(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: busy ? null : sendChat,
                    icon: busy
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
