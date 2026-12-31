import 'dart:async';
import 'dart:convert';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

class CallCaptionLine {
  const CallCaptionLine({
    required this.text,
    required this.fromUser,
    required this.timestamp,
  });

  final String text;
  final bool fromUser;
  final DateTime timestamp;
}

class CallLinkView extends StatefulWidget {
  const CallLinkView({
    super.key,
    required this.localeId,
    required this.languageLabel,
    required this.fontSize,
    required this.isVoiceReplying,
    required this.voiceReplyPartial,
    required this.onToggleVoiceReply,
    required this.onShareText,
    required this.onStateChanged,
  });

  static const String defaultRelayUrl = 'https://karna-call-relay.onrender.com';

  final String localeId;
  final String languageLabel;
  final double fontSize;
  final bool isVoiceReplying;
  final String voiceReplyPartial;
  final VoidCallback onToggleVoiceReply;
  final Future<void> Function(String text) onShareText;
  final void Function({
    required bool isConnecting,
    required bool isActive,
    required bool peerConnected,
    required bool hasTranscript,
  }) onStateChanged;

  @override
  State<CallLinkView> createState() => CallLinkViewState();
}

class CallLinkViewState extends State<CallLinkView> {
  final TextEditingController _replyController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final List<CallCaptionLine> _lines = <CallCaptionLine>[];

  String _relayUrl = CallLinkView.defaultRelayUrl;
  String? _roomId;
  String? _callLink;
  String? _wsPath;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _socketSub;
  Timer? _reconnectTimer;

  bool _isCreating = false;
  bool _isConnecting = false;
  bool _isEnding = false;
  bool _peerConnected = false;
  bool _disposed = false;

  String _partialText = '';
  String _statusText =
      'Creates a 1-tap call link. The caller opens it in their browser — no app needed.';
  String? _errorText;

  bool get isCallActive => _roomId != null && _callLink != null;
  bool get hasTranscript => _lines.isNotEmpty || _partialText.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _notifyParent();
  }

  @override
  void didUpdateWidget(covariant CallLinkView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.localeId != widget.localeId && _socket != null) {
      _sendJson(<String, dynamic>{
        'type': 'lang',
        'lang': _toBcp47(widget.localeId),
      });
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _reconnectTimer?.cancel();
    unawaited(_socketSub?.cancel());
    unawaited(_closeSocketOnly());
    _replyController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  String _toBcp47(String localeId) {
    return localeId.replaceAll('_', '-');
  }

  void _notifyParent() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || !mounted) {
        return;
      }
      widget.onStateChanged(
        isConnecting: _isCreating || _isConnecting,
        isActive: isCallActive,
        peerConnected: _peerConnected,
        hasTranscript: hasTranscript,
      );
    });
  }

  Uri? _normalizeBaseUri(String raw) {
    final String trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) {
      return null;
    }
    final Uri? parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        !parsed.hasScheme ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      return null;
    }
    return parsed;
  }

  Future<void> openRelaySettings() async {
    final String? updated = await showDialog<String>(
      context: context,
      builder: (BuildContext context) {
        return _RelaySettingsDialog(
          initialUrl: _relayUrl,
          defaultUrl: CallLinkView.defaultRelayUrl,
        );
      },
    );

    if (updated == null || _disposed || !mounted) {
      return;
    }
    setState(() {
      _relayUrl = updated;
      _errorText = null;
    });
  }

  void clearCaptions() {
    setState(() {
      _lines.clear();
      _partialText = '';
    });
    _notifyParent();
  }

  void sendSpokenReply(String text) {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) {
      return;
    }
    _dispatchReply(trimmed);
  }

  Future<void> _warmUpServer(Uri baseUri) async {
    final Uri healthUri = baseUri.replace(
      path: '${baseUri.path}/health'.replaceAll('//', '/'),
      query: null,
    );
    await http.get(healthUri).timeout(const Duration(seconds: 50));
  }

  Future<void> _createCallLink() async {
    if (_isCreating) {
      return;
    }

    final Uri? baseUri = _normalizeBaseUri(_relayUrl);
    if (baseUri == null) {
      setState(() {
        _errorText = 'Enter a valid relay server URL.';
      });
      return;
    }

    _reconnectTimer?.cancel();
    _isEnding = false;
    setState(() {
      _isCreating = true;
      _isConnecting = true;
      _errorText = null;
      _statusText = 'Waking up free relay server (up to ~45s on first call)...';
    });
    _notifyParent();

    try {
      await _warmUpServer(baseUri);
      if (_disposed || !mounted) {
        return;
      }

      setState(() {
        _statusText = 'Connecting to relay server...';
      });

      final Uri roomsUri = baseUri.replace(
        path: '${baseUri.path}/api/rooms'.replaceAll('//', '/'),
        query: null,
      );
      final http.Response response = await http
          .post(
            roomsUri,
            headers: const <String, String>{
              'Content-Type': 'application/json',
            },
            body: jsonEncode(<String, String>{
              'lang': _toBcp47(widget.localeId),
            }),
          )
          .timeout(const Duration(seconds: 25));

      if (_disposed || !mounted) {
        return;
      }

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception('Server returned ${response.statusCode}');
      }

      final Object? decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid room response');
      }

      final String? roomId = decoded['roomId'] as String?;
      if (roomId == null || roomId.trim().isEmpty) {
        throw const FormatException('Invalid room response');
      }

      final String joinUrl =
          (decoded['joinUrl'] as String?)?.trim().isNotEmpty == true
              ? (decoded['joinUrl'] as String).trim()
              : '${baseUri.toString()}/r/$roomId';
      final String wsPath =
          (decoded['wsPath'] as String?)?.trim().isNotEmpty == true
              ? (decoded['wsPath'] as String).trim()
              : '/ws?room=${Uri.encodeComponent(roomId)}&role=host';

      setState(() {
        _roomId = roomId;
        _callLink = joinUrl;
        _wsPath = wsPath;
        _peerConnected = false;
        _partialText = '';
        _lines.clear();
        _isCreating = false;
        _statusText = 'Waiting for caller to open the link...';
      });
      _notifyParent();

      await _connectWebSocket();
    } catch (e) {
      debugPrint('Create call link error: $e');
      if (_disposed || !mounted) {
        return;
      }
      setState(() {
        _isCreating = false;
        _isConnecting = false;
        _errorText = 'Could not reach relay server ($e)';
        _statusText =
            'Creates a 1-tap call link. The caller opens it in their browser — no app needed.';
      });
      _notifyParent();
    }
  }

  Future<void> _connectWebSocket() async {
    final Uri? baseUri = _normalizeBaseUri(_relayUrl);
    final String? wsPath = _wsPath;
    if (_disposed || _isEnding || baseUri == null || wsPath == null) {
      return;
    }

    await _closeSocketOnly();

    final Uri pathUri = Uri.parse(wsPath);
    final String wsScheme = baseUri.scheme == 'https' ? 'wss' : 'ws';
    final Uri wsUri = Uri(
      scheme: wsScheme,
      host: baseUri.host,
      port: baseUri.hasPort ? baseUri.port : null,
      path: pathUri.path,
      query: pathUri.hasQuery ? pathUri.query : null,
    );

    if (mounted) {
      setState(() {
        _isConnecting = true;
        _errorText = null;
        if (!_peerConnected) {
          _statusText = 'Connecting to call...';
        }
      });
      _notifyParent();
    }

    try {
      final WebSocket socket = await WebSocket.connect(wsUri.toString())
          .timeout(const Duration(seconds: 20));
      if (_disposed || _isEnding) {
        await socket.close();
        return;
      }

      socket.pingInterval = const Duration(seconds: 25);
      _socket = socket;

      if (mounted) {
        setState(() {
          _isConnecting = false;
          _errorText = null;
          _statusText = _peerConnected
              ? 'Caller connected'
              : 'Waiting for caller to open the link...';
        });
        _notifyParent();
      }

      _sendJson(<String, dynamic>{
        'type': 'lang',
        'lang': _toBcp47(widget.localeId),
      });

      _socketSub = socket.listen(
        _handleMessage,
        onDone: _onSocketClosed,
        onError: (Object error) {
          debugPrint('Call link socket error: $error');
          _onSocketClosed();
        },
        cancelOnError: true,
      );
    } catch (e) {
      debugPrint('WebSocket connect failed: $e');
      if (_disposed || _isEnding || !mounted) {
        return;
      }
      setState(() {
        _isConnecting = false;
        _statusText = 'Reconnecting to call...';
      });
      _notifyParent();
      _scheduleReconnect();
    }
  }

  void _handleMessage(dynamic raw) {
    if (_disposed || !mounted || raw is! String) {
      return;
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (e) {
      debugPrint('Invalid WS payload: $e');
      return;
    }

    if (decoded is! Map<String, dynamic>) {
      return;
    }

    final String type = decoded['type'] as String? ?? '';
    switch (type) {
      case 'room':
        final bool connected = decoded['peerConnected'] == true;
        setState(() {
          _peerConnected = connected;
          _statusText = connected
              ? 'Caller connected'
              : 'Waiting for caller to open the link...';
        });
        _notifyParent();
      case 'peer':
        final bool connected = decoded['connected'] == true;
        setState(() {
          _peerConnected = connected;
          _statusText = connected ? 'Caller connected' : 'Caller left the call';
        });
        _notifyParent();
      case 'caption':
        final String text = (decoded['text'] as String? ?? '').trim();
        if (text.isEmpty) {
          return;
        }
        final bool isFinal = decoded['isFinal'] == true;
        setState(() {
          if (isFinal) {
            final bool isDuplicate = _lines.isNotEmpty &&
                !_lines.last.fromUser &&
                _lines.last.text == text;
            if (!isDuplicate) {
              _lines.add(
                CallCaptionLine(
                  text: text,
                  fromUser: false,
                  timestamp: DateTime.now(),
                ),
              );
            }
            _partialText = '';
          } else {
            _partialText = text;
          }
        });
        _notifyParent();
        _scrollToBottom();
      case 'hangup':
        setState(() {
          _peerConnected = false;
          _partialText = '';
          _statusText = 'Caller left the call';
        });
        _notifyParent();
      default:
        break;
    }
  }

  void _onSocketClosed() {
    _socket = null;
    if (_disposed || _isEnding || !isCallActive || !mounted) {
      return;
    }
    setState(() {
      _isConnecting = true;
      _statusText = 'Reconnecting to call...';
    });
    _notifyParent();
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    if (_disposed || _isEnding || !isCallActive) {
      return;
    }
    _reconnectTimer = Timer(const Duration(seconds: 2), () {
      if (!_disposed && !_isEnding && isCallActive) {
        unawaited(_connectWebSocket());
      }
    });
  }

  void _sendJson(Map<String, dynamic> payload) {
    final WebSocket? socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) {
      return;
    }
    try {
      socket.add(jsonEncode(payload));
    } catch (e) {
      debugPrint('Failed to send WS message: $e');
    }
  }

  Future<void> _closeSocketOnly() async {
    final StreamSubscription<dynamic>? sub = _socketSub;
    _socketSub = null;
    await sub?.cancel();

    final WebSocket? socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        await socket.close();
      } catch (_) {
        // Ignore close errors during teardown.
      }
    }
  }

  void _sendReply() {
    final String text = _replyController.text.trim();
    if (text.isEmpty) {
      return;
    }
    _replyController.clear();
    _dispatchReply(text);
  }

  void _dispatchReply(String text) {
    if (!isCallActive) {
      return;
    }
    _sendJson(<String, dynamic>{
      'type': 'reply',
      'text': text,
      'speak': true,
    });
    setState(() {
      _lines.add(
        CallCaptionLine(
          text: text,
          fromUser: true,
          timestamp: DateTime.now(),
        ),
      );
    });
    _notifyParent();
    _scrollToBottom();
  }

  Future<void> _copyLink() async {
    final String? link = _callLink;
    if (link == null) {
      return;
    }
    await Clipboard.setData(ClipboardData(text: link));
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Call link copied'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _shareLink() async {
    final String? link = _callLink;
    if (link == null) {
      return;
    }
    await widget.onShareText('Join my KARNA live-captioned call: $link');
  }

  Future<void> _endCall() async {
    _isEnding = true;
    _reconnectTimer?.cancel();
    if (widget.isVoiceReplying) {
      widget.onToggleVoiceReply();
    }
    _sendJson(const <String, dynamic>{'type': 'hangup'});
    await _closeSocketOnly();
    if (_disposed || !mounted) {
      return;
    }
    setState(() {
      _roomId = null;
      _callLink = null;
      _wsPath = null;
      _peerConnected = false;
      _isConnecting = false;
      _partialText = '';
      _statusText = 'Call disconnected.';
    });
    _notifyParent();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || !_scrollController.hasClients) {
        return;
      }
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!isCallActive) {
      return _buildSetupView();
    }
    return _buildActiveCallView();
  }

  Widget _buildSetupView() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: const Color(0xFF101010),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0xFF2E2E2E), width: 1.5),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.link_rounded,
                size: 52,
                color: Color(0xFF00E676),
              ),
              const SizedBox(height: 12),
              const Text(
                'Call Link',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _statusText,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 14,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Spoken language: ${widget.languageLabel}',
                style: const TextStyle(
                  color: Color(0xFF00E676),
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (_errorText != null) ...<Widget>[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF3A1212),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFFF5252)),
                  ),
                  child: Text(
                    _errorText!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFFFFCDD2),
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                height: 56,
                child: ElevatedButton.icon(
                  onPressed:
                      _isCreating ? null : () => unawaited(_createCallLink()),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF00E676),
                    foregroundColor: Colors.black,
                    disabledBackgroundColor: const Color(0xFF1B5E20),
                    disabledForegroundColor: Colors.white70,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  icon: _isCreating
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.add_link, size: 24),
                  label: Text(
                    _isCreating ? 'CONNECTING...' : 'CREATE CALL LINK',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextButton.icon(
                onPressed: () => unawaited(openRelaySettings()),
                icon: const Icon(
                  Icons.settings_outlined,
                  size: 18,
                  color: Colors.white70,
                ),
                label: const Text(
                  'Relay server settings',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActiveCallView() {
    final Color statusColor = _peerConnected
        ? const Color(0xFF00E676)
        : (_isConnecting ? const Color(0xFF40C4FF) : const Color(0xFFFFC107));

    return Column(
      children: <Widget>[
        Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(10, 6, 10, 4),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: const Color(0xFF121212),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: statusColor, width: 1.5),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(
                    _peerConnected
                        ? Icons.person_outline
                        : Icons.hourglass_top_rounded,
                    color: statusColor,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _statusText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: statusColor,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SelectableText(
                _callLink!,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => unawaited(_copyLink()),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Color(0xFF616161)),
                        padding: const EdgeInsets.symmetric(vertical: 8),
                      ),
                      icon: const Icon(Icons.copy, size: 16),
                      label: const Text(
                        'COPY',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () => unawaited(_shareLink()),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF00E676),
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(vertical: 8),
                      ),
                      icon: const Icon(Icons.share, size: 16),
                      label: const Text(
                        'SHARE LINK',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: _lines.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Text(
                      _peerConnected
                          ? 'Caller connected.\nLive captions will appear here.'
                          : 'Share the link above.\nWaiting for caller to open the link...',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white54,
                        fontSize: (widget.fontSize * 0.7).clamp(16.0, 24.0),
                        height: 1.4,
                      ),
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                  itemCount: _lines.length,
                  itemBuilder: (BuildContext context, int index) {
                    final CallCaptionLine line = _lines[index];
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Column(
                        crossAxisAlignment: line.fromUser
                            ? CrossAxisAlignment.end
                            : CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            line.fromUser ? 'YOU REPLIED' : 'CALLER',
                            style: TextStyle(
                              color: line.fromUser
                                  ? const Color(0xFFFFC107)
                                  : const Color(0xFF00E676),
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.5,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: line.fromUser
                                  ? const Color(0xFF261D00)
                                  : const Color(0xFF082414),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: line.fromUser
                                    ? const Color(0xFFFFC107)
                                    : const Color(0xFF00E676),
                                width: 1,
                              ),
                            ),
                            child: SelectableText(
                              line.fromUser ? 'You: ${line.text}' : line.text,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: widget.fontSize,
                                height: 1.32,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
        if (_partialText.isNotEmpty || widget.voiceReplyPartial.isNotEmpty)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(10, 2, 10, 6),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: widget.isVoiceReplying
                  ? const Color(0xFF261D00)
                  : const Color(0xFF062412),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: widget.isVoiceReplying
                    ? const Color(0xFFFFC107)
                    : const Color(0xFF00E676),
                width: 2,
              ),
            ),
            child: Text(
              widget.isVoiceReplying && widget.voiceReplyPartial.isNotEmpty
                  ? 'You: ${widget.voiceReplyPartial}'
                  : _partialText,
              style: TextStyle(
                color: widget.isVoiceReplying
                    ? const Color(0xFFFFE082)
                    : const Color(0xFFCCFFE5),
                fontSize: widget.fontSize,
                fontWeight: FontWeight.w700,
                height: 1.3,
              ),
            ),
          ),
        Container(
          color: const Color(0xFF0A0A0A),
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _replyController,
                      style: const TextStyle(color: Colors.white, fontSize: 15),
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _sendReply(),
                      decoration: InputDecoration(
                        hintText: 'Or type reply (spoken to caller)',
                        hintStyle: const TextStyle(color: Colors.white54),
                        filled: true,
                        fillColor: const Color(0xFF1A1A1A),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide:
                              const BorderSide(color: Color(0xFF424242)),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide:
                              const BorderSide(color: Color(0xFF424242)),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                            color: Color(0xFF00E676),
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    tooltip: 'Send reply',
                    onPressed: _sendReply,
                    style: IconButton.styleFrom(
                      backgroundColor: const Color(0xFF00E676),
                      foregroundColor: Colors.black,
                      minimumSize: const Size(48, 48),
                    ),
                    icon: const Icon(Icons.send_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: SizedBox(
                      height: 50,
                      child: ElevatedButton.icon(
                        onPressed: widget.onToggleVoiceReply,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: widget.isVoiceReplying
                              ? const Color(0xFFFFC107)
                              : const Color(0xFF262626),
                          foregroundColor: widget.isVoiceReplying
                              ? Colors.black
                              : Colors.white,
                          side: const BorderSide(
                            color: Color(0xFFFFC107),
                            width: 1.5,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        icon: Icon(
                          widget.isVoiceReplying ? Icons.stop : Icons.mic,
                          size: 22,
                        ),
                        label: Text(
                          widget.isVoiceReplying
                              ? 'Stop speaking'
                              : 'Speak reply',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    height: 50,
                    child: ElevatedButton.icon(
                      onPressed: () => unawaited(_endCall()),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFD32F2F),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: const Icon(Icons.call_end, size: 20),
                      label: const Text(
                        'END CALL',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _RelaySettingsDialog extends StatefulWidget {
  const _RelaySettingsDialog({
    required this.initialUrl,
    required this.defaultUrl,
  });

  final String initialUrl;
  final String defaultUrl;

  @override
  State<_RelaySettingsDialog> createState() => _RelaySettingsDialogState();
}

class _RelaySettingsDialogState extends State<_RelaySettingsDialog> {
  late final TextEditingController _controller;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialUrl);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final String trimmed =
        _controller.text.trim().replaceAll(RegExp(r'/+$'), '');
    final Uri? parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        !parsed.hasScheme ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      setState(() {
        _validationError = 'Enter a valid relay server URL.';
      });
      return;
    }
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: const Color(0xFF181818),
      title: const Text(
        'Relay server settings',
        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
      ),
      content: TextField(
        controller: _controller,
        style: const TextStyle(color: Colors.white),
        keyboardType: TextInputType.url,
        decoration: InputDecoration(
          labelText: 'KARNA relay server URL',
          labelStyle: const TextStyle(color: Colors.white70),
          errorText: _validationError,
          border: const OutlineInputBorder(),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () {
            _controller.text = widget.defaultUrl;
            setState(() => _validationError = null);
          },
          child: const Text('Reset'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _save,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF00E676),
            foregroundColor: Colors.black,
          ),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
