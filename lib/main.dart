import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

const String kDefaultBaseUrl = String.fromEnvironment(
  'NEMO_BASE_URL',
  defaultValue: 'http://164.52.193.40:8000',
);

const MethodChannel _pickerChannel = MethodChannel('nemo/picker');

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
        colorSchemeSeed: const Color(0xFF0B2545),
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
  final String baseUrl = kDefaultBaseUrl;
  final input = TextEditingController();
  final scroll = ScrollController();
  final List<Msg> messages = [];
  bool busy = false;
  String status = 'Ready';

  Uri u(String path) => Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}$path');

  @override
  void initState() {
    super.initState();
    loadHistory();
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

  Future<void> pickAndUploadFile() async {
    if (busy) return;
    try {
      final res = await _pickerChannel.invokeMethod('pickFile');
      if (res == null) return;
      final path = (res['path'] ?? '').toString();
      final name = (res['name'] ?? 'upload.bin').toString();
      if (path.isEmpty) return;

      setState(() {
        busy = true;
        status = 'Uploading $name...';
      });

      final req = http.MultipartRequest('POST', u('/rag/upload'));
      req.files.add(await http.MultipartFile.fromPath('file', path, filename: name));
      final streamed = await req.send().timeout(const Duration(seconds: 120));
      final body = await streamed.stream.bytesToString();

      setState(() {
        messages.add(
          Msg(
            'assistant',
            streamed.statusCode >= 200 && streamed.statusCode < 300
                ? 'Uploaded $name'
                : 'Upload failed (${streamed.statusCode}): $body',
          ),
        );
        status = 'Connected';
      });
    } catch (e) {
      setState(() {
        messages.add(Msg('assistant', 'Upload error: $e'));
        status = 'Error';
      });
    } finally {
      if (mounted) {
        setState(() => busy = false);
        scrollEnd();
      }
    }
  }

  Future<void> startVoiceInput() async {
    if (busy) return;
    try {
      final text = await _pickerChannel.invokeMethod<String>('voiceInput');
      if (text == null || text.trim().isEmpty) return;
      setState(() {
        final current = input.text.trim();
        input.text = current.isEmpty ? text.trim() : '$current ${text.trim()}';
        input.selection = TextSelection.fromPosition(TextPosition(offset: input.text.length));
      });
    } catch (e) {
      setState(() => status = 'Voice error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: const Color(0xFF0A0F1A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0A0F1A),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('NEMO'),
            Text(status, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          ],
        ),
      ),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Center(
                  child: Container(
                    width: 156,
                    height: 156,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: const Color(0xFF0D2B52),
                      border: Border.all(color: const Color(0xFF1D4ED8).withValues(alpha: 0.5), width: 2),
                    ),
                    padding: const EdgeInsets.all(14),
                    child: ClipOval(
                      child: Image.asset(
                        'assets/nemo_logo.jpeg',
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),
                ListView.builder(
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
                            color: isUser ? const Color(0xFF133A6B) : const Color(0xFF131B2E),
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
                                      Text('edited', style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant)),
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
              ],
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: const Color(0xFF111827),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.add),
                            onPressed: busy ? null : pickAndUploadFile,
                            tooltip: 'Upload file',
                          ),
                          Expanded(
                            child: TextField(
                              controller: input,
                              minLines: 1,
                              maxLines: 5,
                              decoration: const InputDecoration(
                                hintText: 'Ask NEMO...',
                                border: InputBorder.none,
                                contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                              ),
                              onSubmitted: (_) => sendChat(),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.mic, size: 20),
                            onPressed: busy ? null : startVoiceInput,
                            tooltip: 'Voice command',
                          ),
                        ],
                      ),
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
