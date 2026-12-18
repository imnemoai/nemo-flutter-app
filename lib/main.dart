import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

const String kNemoBaseUrl = String.fromEnvironment(
  'NEMO_BASE_URL',
  defaultValue: 'http://164.52.193.40:8000',
);

void main() {
  runApp(const NemoApp());
}

class NemoApp extends StatelessWidget {
  const NemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NEMO',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0F766E),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const NemoChatScreen(),
    );
  }
}

class ChatMessage {
  final String role; // 'user' or 'assistant'
  final String text;

  ChatMessage({required this.role, required this.text});
}

class NemoChatScreen extends StatefulWidget {
  const NemoChatScreen({super.key});

  @override
  State<NemoChatScreen> createState() => _NemoChatScreenState();
}

class _NemoChatScreenState extends State<NemoChatScreen> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final List<ChatMessage> _messages = [];

  bool _sending = false;
  bool _uploading = false;
  bool _loadingHistory = false;
  String? _statusNote;

  Uri _uri(String path) {
    final base = kNemoBaseUrl.endsWith('/')
        ? kNemoBaseUrl.substring(0, kNemoBaseUrl.length - 1)
        : kNemoBaseUrl;
    return Uri.parse('$base$path');
  }

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  String _extractReplyText(dynamic data) {
    if (data is Map) {
      for (final key in ['reply', 'response', 'answer', 'message', 'text', 'content']) {
        final v = data[key];
        if (v is String && v.trim().isNotEmpty) return v;
      }
      return const JsonEncoder.withIndent('  ').convert(data);
    }
    return data?.toString() ?? '';
  }

  Future<void> _loadHistory() async {
    setState(() {
      _loadingHistory = true;
      _statusNote = null;
    });
    try {
      final res = await http.get(_uri('/history')).timeout(const Duration(seconds: 20));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        final list = decoded is List
            ? decoded
            : (decoded is Map && decoded['history'] is List
                ? decoded['history'] as List
                : (decoded is Map && decoded['messages'] is List
                    ? decoded['messages'] as List
                    : <dynamic>[]));

        final parsed = <ChatMessage>[];
        for (final item in list) {
          if (item is Map) {
            final role = (item['role'] ?? 'assistant').toString();
            final text = (item['content'] ?? item['text'] ?? item['message'] ?? item['reply'] ?? '').toString();
            if (text.isNotEmpty) {
              parsed.add(ChatMessage(role: role, text: text));
            }
          }
        }
        setState(() {
          _messages
            ..clear()
            ..addAll(parsed);
        });
        _scrollToBottom();
      } else {
        setState(() => _statusNote = 'History error: HTTP ${res.statusCode}');
      }
    } catch (e) {
      setState(() => _statusNote = 'Could not load history: $e');
    } finally {
      if (mounted) setState(() => _loadingHistory = false);
    }
  }

  Future<void> _clearHistory() async {
    try {
      final res = await http.delete(_uri('/history')).timeout(const Duration(seconds: 15));
      if (res.statusCode == 200 || res.statusCode == 204) {
        setState(() {
          _messages.clear();
          _statusNote = 'History cleared';
        });
      } else {
        setState(() => _statusNote = 'Clear failed: HTTP ${res.statusCode}');
      }
    } catch (e) {
      setState(() => _statusNote = 'Clear error: $e');
    }
  }

  Future<void> _sendMessage() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _sending) return;

    _controller.clear();
    setState(() {
      _messages.add(ChatMessage(role: 'user', text: text));
      _sending = true;
      _statusNote = null;
    });
    _scrollToBottom();

    try {
      final res = await http
          .post(
            _uri('/chat'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'message': text}),
          )
          .timeout(const Duration(seconds: 120));

      if (res.statusCode == 200) {
        dynamic decoded;
        try {
          decoded = jsonDecode(res.body);
        } catch (_) {
          decoded = res.body;
        }
        final reply = _extractReplyText(decoded);
        setState(() {
          _messages.add(ChatMessage(role: 'assistant', text: reply));
        });
      } else {
        setState(() {
          _messages.add(ChatMessage(
            role: 'assistant',
            text: 'Server error (HTTP ${res.statusCode}): ${res.body}',
          ));
        });
      }
    } catch (e) {
      setState(() {
        _messages.add(ChatMessage(role: 'assistant', text: 'Connection error: $e'));
      });
    } finally {
      if (mounted) {
        setState(() => _sending = false);
        _scrollToBottom();
      }
    }
  }

  Future<void> _uploadRagFile() async {
    if (_uploading) return;
    final picked = await FilePicker.platform.pickFiles(withData: true);
    if (picked == null || picked.files.isEmpty) return;

    final file = picked.files.first;
    setState(() {
      _uploading = true;
      _statusNote = 'Uploading ${file.name}...';
    });

    try {
      final request = http.MultipartRequest('POST', _uri('/rag/upload'));
      if (file.bytes != null) {
        request.files.add(
          http.MultipartFile.fromBytes('file', file.bytes!, filename: file.name),
        );
      } else if (file.path != null) {
        request.files.add(
          await http.MultipartFile.fromPath('file', file.path!, filename: file.name),
        );
      } else {
        setState(() => _statusNote = 'Unable to read selected file');
        return;
      }

      final streamed = await request.send().timeout(const Duration(seconds: 120));
      final body = await streamed.stream.bytesToString();
      if (streamed.statusCode == 200) {
        setState(() => _statusNote = 'Uploaded ${file.name}');
      } else {
        setState(() => _statusNote = 'Upload failed (${streamed.statusCode}): $body');
      }
    } catch (e) {
      setState(() => _statusNote = 'Upload error: $e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('NEMO'),
        actions: [
          IconButton(
            tooltip: 'Upload RAG file',
            onPressed: _uploading ? null : _uploadRagFile,
            icon: _uploading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.upload_file),
          ),
          IconButton(
            tooltip: 'Refresh history',
            onPressed: _loadingHistory ? null : _loadHistory,
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: 'Clear history',
            onPressed: _clearHistory,
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_statusNote != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              color: cs.surfaceContainerHighest,
              child: Text(_statusNote!, style: const TextStyle(fontSize: 12)),
            ),
          Expanded(
            child: _messages.isEmpty
                ? Center(
                    child: Text(
                      _loadingHistory
                          ? 'Loading history...'
                          : 'Ask NEMO anything\n($kNemoBaseUrl)',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.all(12),
                    itemCount: _messages.length,
                    itemBuilder: (context, index) {
                      final m = _messages[index];
                      final isUser = m.role.toLowerCase() == 'user';
                      return Align(
                        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.of(context).size.width * 0.82,
                          ),
                          decoration: BoxDecoration(
                            color: isUser ? cs.primaryContainer : cs.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: SelectableText(m.text),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _sendMessage(),
                      decoration: InputDecoration(
                        hintText: 'Message NEMO...',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : _sendMessage,
                    icon: _sending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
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
