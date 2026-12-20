import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:phone_state/phone_state.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:torch_light/torch_light.dart';
import 'package:vibration/vibration.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.black,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.black,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const KarnaLiveCaptionsApp());
}

enum CaptionLanguage {
  englishIndia(localeId: 'en_IN', label: 'English', shortCode: 'EN'),
  kannadaIndia(localeId: 'kn_IN', label: 'ಕನ್ನಡ', shortCode: 'KN'),
  teluguIndia(localeId: 'te_IN', label: 'తెలుగు', shortCode: 'TE');

  const CaptionLanguage({
    required this.localeId,
    required this.label,
    required this.shortCode,
  });

  final String localeId;
  final String label;
  final String shortCode;
}

enum CaptionEngineStatus {
  stopped,
  live,
  paused,
  reconnecting,
}

class CaptionEntry {
  const CaptionEntry({
    required this.text,
    required this.language,
    required this.timestamp,
  });

  final String text;
  final CaptionLanguage language;
  final DateTime timestamp;
}

class KarnaLiveCaptionsApp extends StatelessWidget {
  const KarnaLiveCaptionsApp({super.key});

  @override
  Widget build(BuildContext context) {
    const Color accentGreen = Color(0xFF00E676);
    const Color bgBlack = Color(0xFF000000);
    const Color surfaceDark = Color(0xFF121212);

    return MaterialApp(
      title: 'KARNA Live Captions',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: true,
        scaffoldBackgroundColor: bgBlack,
        colorScheme: const ColorScheme.dark(
          primary: accentGreen,
          onPrimary: Colors.black,
          secondary: Color(0xFFFFC107),
          onSecondary: Colors.black,
          surface: surfaceDark,
          onSurface: Colors.white,
          error: Color(0xFFFF5252),
          onError: Colors.black,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF0A0A0A),
          foregroundColor: Colors.white,
          elevation: 0,
          surfaceTintColor: Colors.transparent,
        ),
      ),
      home: const LiveCaptionScreen(),
    );
  }
}

class LiveCaptionScreen extends StatefulWidget {
  const LiveCaptionScreen({super.key});

  @override
  State<LiveCaptionScreen> createState() => _LiveCaptionScreenState();
}

class _LiveCaptionScreenState extends State<LiveCaptionScreen>
    with WidgetsBindingObserver {
  static const MethodChannel _audioChannel =
      MethodChannel('com.karna.livecaptions/audio');

  static const double _minFontSize = 20.0;
  static const double _maxFontSize = 44.0;
  static const double _fontSizeStep = 2.0;

  static const Duration _normalRestartDelay = Duration(milliseconds: 280);
  static const Duration _errorRestartDelay = Duration(milliseconds: 420);
  static const Duration _torchBlinkInterval = Duration(milliseconds: 450);

  final SpeechToText _speech = SpeechToText();
  final ScrollController _scrollController = ScrollController();

  final List<CaptionEntry> _committedEntries = <CaptionEntry>[];
  String _livePartial = '';
  double _fontSize = 28.0;

  CaptionLanguage _selectedLanguage = CaptionLanguage.englishIndia;
  CaptionEngineStatus _engineStatus = CaptionEngineStatus.stopped;

  bool _speechInitialized = false;
  List<LocaleName> _availableLocales = <LocaleName>[];
  final Set<CaptionLanguage> _onlineFallbackLanguages = <CaptionLanguage>{};

  bool _captionsActive = false;
  bool _isHoldingPause = false;
  int _activeHoldPointers = 0;
  bool _isSwitchingLanguage = false;
  bool _isRestartPending = false;
  bool _isStartingSession = false;
  int _consecutiveErrors = 0;
  String? _statusHint;

  bool _speakerphoneOn = false;
  bool _autoStartOnCalls = true;
  bool _phonePermissionGranted = false;
  bool _micPermissionGranted = false;
  bool _micPermissionPermanentlyDenied = false;

  StreamSubscription<PhoneState>? _phoneStateSubscription;
  PhoneStateStatus _callStatus = PhoneStateStatus.NOTHING;
  String? _callNumber;
  Timer? _callEndedBannerTimer;

  bool _incomingAlertActive = false;
  Timer? _torchTimer;
  bool _torchOn = false;
  bool _bannerPulseOn = false;

  Timer? _restartTimer;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _restartTimer?.cancel();
    _callEndedBannerTimer?.cancel();
    unawaited(_phoneStateSubscription?.cancel());
    unawaited(_stopIncomingAlert());
    unawaited(_stopSpeechEngine());
    unawaited(_setWakelock(false));
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_syncSpeakerphoneState());
      unawaited(_refreshPermissionFlags());
      if (_captionsActive && !_isHoldingPause && !_speech.isListening) {
        _scheduleRestart(delay: _normalRestartDelay);
      }
    }
  }

  Future<void> _bootstrap() async {
    await _requestStartupPermissions();
    await _syncSpeakerphoneState();
    await _initSpeechRecognizer();
    _listenToPhoneState();
  }

  Future<void> _requestStartupPermissions() async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return;
    }

    try {
      final Map<Permission, PermissionStatus> statuses = await <Permission>[
        Permission.microphone,
        Permission.phone,
        Permission.camera,
      ].request();

      if (_disposed || !mounted) {
        return;
      }

      final PermissionStatus? micStatus = statuses[Permission.microphone];
      final PermissionStatus? phoneStatus = statuses[Permission.phone];

      setState(() {
        _micPermissionGranted = micStatus?.isGranted ?? false;
        _micPermissionPermanentlyDenied =
            micStatus?.isPermanentlyDenied ?? false;
        _phonePermissionGranted = phoneStatus?.isGranted ?? false;
        if (!_micPermissionGranted) {
          _statusHint = _micPermissionPermanentlyDenied
              ? 'Microphone permission permanently denied. Enable in Settings.'
              : 'Microphone permission is required for live captions.';
        } else if (!_phonePermissionGranted && Platform.isAndroid) {
          _statusHint =
              'Phone permission not granted — auto-start on calls unavailable.';
        }
      });
    } catch (e) {
      debugPrint('Permission request failed: $e');
    }
  }

  Future<void> _refreshPermissionFlags() async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return;
    }

    try {
      final PermissionStatus micStatus = await Permission.microphone.status;
      final PermissionStatus phoneStatus = await Permission.phone.status;
      if (_disposed || !mounted) {
        return;
      }
      setState(() {
        _micPermissionGranted = micStatus.isGranted;
        _micPermissionPermanentlyDenied = micStatus.isPermanentlyDenied;
        _phonePermissionGranted = phoneStatus.isGranted;
      });
    } catch (e) {
      debugPrint('Permission status refresh failed: $e');
    }
  }

  Future<bool> _ensureMicrophonePermission() async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return true;
    }
    try {
      final PermissionStatus current = await Permission.microphone.status;
      if (current.isGranted) {
        if (mounted) {
          setState(() {
            _micPermissionGranted = true;
            _micPermissionPermanentlyDenied = false;
          });
        }
        return true;
      }

      final PermissionStatus requested = await Permission.microphone.request();
      final bool granted = requested.isGranted;
      if (mounted) {
        setState(() {
          _micPermissionGranted = granted;
          _micPermissionPermanentlyDenied = requested.isPermanentlyDenied;
          if (!granted) {
            _statusHint = requested.isPermanentlyDenied
                ? 'Microphone permission permanently denied. Tap Settings to enable.'
                : 'Microphone permission is required to start live captions.';
          }
        });
      }
      return granted;
    } catch (e) {
      debugPrint('Microphone permission error: $e');
      return false;
    }
  }

  Future<void> _initSpeechRecognizer() async {
    try {
      final bool available = await _speech.initialize(
        onStatus: _onSpeechStatus,
        onError: _onSpeechError,
      );

      List<LocaleName> locales = <LocaleName>[];
      if (available) {
        try {
          locales = await _speech.locales();
        } catch (e) {
          debugPrint('Could not query speech locales: $e');
        }
      }

      if (_disposed || !mounted) {
        return;
      }

      setState(() {
        _speechInitialized = available;
        _availableLocales = locales;
        if (!available) {
          _statusHint =
              'Speech recognition service unavailable on this device.';
        }
      });
    } catch (e) {
      debugPrint('Speech initialize failed: $e');
      if (_disposed || !mounted) {
        return;
      }
      setState(() {
        _speechInitialized = false;
        _statusHint = 'Could not initialize speech recognizer.';
      });
    }
  }

  String _resolveLocaleId(CaptionLanguage language) {
    final String targetNormalized =
        language.localeId.toLowerCase().replaceAll('-', '_');
    final String targetLangPrefix = targetNormalized.split('_').first;

    for (final LocaleName locale in _availableLocales) {
      final String candidate =
          locale.localeId.toLowerCase().replaceAll('-', '_');
      if (candidate == targetNormalized) {
        return locale.localeId;
      }
    }

    for (final LocaleName locale in _availableLocales) {
      final String candidate =
          locale.localeId.toLowerCase().replaceAll('-', '_');
      if (candidate.startsWith('${targetLangPrefix}_')) {
        return locale.localeId;
      }
    }

    return language.localeId;
  }

  void _listenToPhoneState() {
    if (!Platform.isAndroid && !Platform.isIOS) {
      return;
    }

    _phoneStateSubscription?.cancel();
    _phoneStateSubscription = PhoneState.stream.listen(
      (PhoneState event) {
        unawaited(_handlePhoneStateChange(event));
      },
      onError: (Object error) {
        debugPrint('PhoneState stream error: $error');
      },
    );
  }

  Future<void> _handlePhoneStateChange(PhoneState event) async {
    if (_disposed || !mounted) {
      return;
    }

    _callEndedBannerTimer?.cancel();
    final PhoneStateStatus status = event.status;
    final String? number =
        (event.number != null && event.number!.trim().isNotEmpty)
            ? event.number!.trim()
            : null;

    setState(() {
      _callStatus = status;
      if (number != null) {
        _callNumber = number;
      } else if (status == PhoneStateStatus.NOTHING ||
          status == PhoneStateStatus.CALL_ENDED) {
        _callNumber = null;
      }
    });

    switch (status) {
      case PhoneStateStatus.CALL_INCOMING:
        await _startIncomingAlert();
      case PhoneStateStatus.CALL_STARTED:
        await _stopIncomingAlert();
        if (_autoStartOnCalls) {
          await _setSpeakerphone(true);
          await _setWakelock(true);
          await _startCaptions();
        }
      case PhoneStateStatus.CALL_ENDED:
        await _stopIncomingAlert();
        await _setSpeakerphone(false);
        await _setWakelock(false);
        await _stopCaptions();
        _callEndedBannerTimer = Timer(const Duration(seconds: 4), () {
          if (_disposed || !mounted) {
            return;
          }
          if (_callStatus == PhoneStateStatus.CALL_ENDED) {
            setState(() {
              _callStatus = PhoneStateStatus.NOTHING;
            });
          }
        });
      case PhoneStateStatus.CALL_OUTGOING:
        await _stopIncomingAlert();
      case PhoneStateStatus.NOTHING:
        await _stopIncomingAlert();
    }
  }

  Future<void> _startIncomingAlert() async {
    if (_incomingAlertActive) {
      return;
    }

    _incomingAlertActive = true;
    if (mounted) {
      setState(() {
        _bannerPulseOn = true;
      });
    }

    try {
      final bool hasVibrator = await Vibration.hasVibrator();
      if (hasVibrator && _incomingAlertActive && !_disposed) {
        await Vibration.vibrate(
          pattern: const <int>[0, 500, 300, 500, 300, 800, 600],
          repeat: 0,
        );
      }
    } catch (e) {
      debugPrint('Vibration alert error: $e');
    }

    bool torchAvailable = false;
    try {
      torchAvailable = await TorchLight.isTorchAvailable();
    } catch (e) {
      debugPrint('Torch availability check error: $e');
    }

    _torchTimer?.cancel();
    _torchTimer = Timer.periodic(_torchBlinkInterval, (_) {
      if (!_incomingAlertActive || _disposed) {
        unawaited(_stopIncomingAlert());
        return;
      }

      if (mounted) {
        setState(() {
          _bannerPulseOn = !_bannerPulseOn;
        });
      }

      if (torchAvailable) {
        unawaited(_toggleTorchBlink());
      }
    });
  }

  Future<void> _toggleTorchBlink() async {
    try {
      if (_torchOn) {
        await TorchLight.disableTorch();
        _torchOn = false;
      } else {
        await TorchLight.enableTorch();
        _torchOn = true;
      }
    } catch (e) {
      debugPrint('Torch blink error: $e');
    }
  }

  Future<void> _stopIncomingAlert() async {
    _incomingAlertActive = false;
    _torchTimer?.cancel();
    _torchTimer = null;

    if (mounted && _bannerPulseOn) {
      setState(() {
        _bannerPulseOn = false;
      });
    }

    try {
      await Vibration.cancel();
    } catch (e) {
      debugPrint('Vibration cancel error: $e');
    }

    if (_torchOn) {
      try {
        await TorchLight.disableTorch();
      } catch (e) {
        debugPrint('Torch disable error: $e');
      } finally {
        _torchOn = false;
      }
    }
  }

  Future<void> _setWakelock(bool enable) async {
    try {
      if (enable) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (e) {
      debugPrint('Wakelock error ($enable): $e');
    }
  }

  Future<void> _setSpeakerphone(bool enable) async {
    if (!Platform.isAndroid) {
      return;
    }

    try {
      final bool? result = await _audioChannel.invokeMethod<bool>(
        'setSpeakerphone',
        <String, dynamic>{'enable': enable},
      );
      if (_disposed || !mounted) {
        return;
      }
      setState(() {
        _speakerphoneOn = result ?? enable;
      });
    } on PlatformException catch (e) {
      debugPrint('Speakerphone PlatformException: ${e.code} ${e.message}');
      if (mounted) {
        setState(() {
          _statusHint = 'Speakerphone error: ${e.message ?? e.code}';
        });
      }
    } catch (e) {
      debugPrint('Speakerphone error: $e');
    }
  }

  Future<void> _syncSpeakerphoneState() async {
    if (!Platform.isAndroid) {
      return;
    }

    try {
      final bool? isOn =
          await _audioChannel.invokeMethod<bool>('isSpeakerphoneOn');
      if (_disposed || !mounted || isOn == null) {
        return;
      }
      setState(() {
        _speakerphoneOn = isOn;
      });
    } catch (e) {
      debugPrint('Could not query speakerphone state: $e');
    }
  }

  Future<void> _toggleCaptions() async {
    if (_captionsActive) {
      await _stopCaptions();
    } else {
      await _startCaptions();
    }
  }

  Future<void> _startCaptions() async {
    final bool hasMic = await _ensureMicrophonePermission();
    if (!hasMic || _disposed || !mounted) {
      return;
    }

    if (!_speechInitialized) {
      await _initSpeechRecognizer();
      if (!_speechInitialized || _disposed || !mounted) {
        return;
      }
    }

    _restartTimer?.cancel();
    _isRestartPending = false;
    _consecutiveErrors = 0;

    setState(() {
      _captionsActive = true;
      _statusHint = null;
      _engineStatus = _isHoldingPause
          ? CaptionEngineStatus.paused
          : CaptionEngineStatus.reconnecting;
    });

    await _setWakelock(true);

    if (!_isHoldingPause) {
      await _startListenSession();
    }
  }

  Future<void> _stopCaptions() async {
    _restartTimer?.cancel();
    _isRestartPending = false;
    _consecutiveErrors = 0;
    _commitLivePartial();

    if (!_disposed && mounted) {
      setState(() {
        _captionsActive = false;
        _isHoldingPause = false;
        _activeHoldPointers = 0;
        _engineStatus = CaptionEngineStatus.stopped;
      });
    } else {
      _captionsActive = false;
      _isHoldingPause = false;
      _activeHoldPointers = 0;
    }

    await _stopSpeechEngine();

    if (_callStatus != PhoneStateStatus.CALL_STARTED) {
      await _setWakelock(false);
    }
  }

  Future<void> _stopSpeechEngine() async {
    try {
      if (_speech.isListening) {
        await _speech.stop();
      }
    } catch (e) {
      debugPrint('Speech stop error: $e');
      try {
        await _speech.cancel();
      } catch (cancelError) {
        debugPrint('Speech cancel error: $cancelError');
      }
    }
  }

  Future<void> _startListenSession() async {
    if (_disposed ||
        !_captionsActive ||
        _isHoldingPause ||
        _isSwitchingLanguage ||
        _isStartingSession ||
        !_speechInitialized) {
      return;
    }

    if (_speech.isListening) {
      return;
    }

    _isStartingSession = true;
    final String localeId = _resolveLocaleId(_selectedLanguage);
    final bool preferOnDevice =
        !_onlineFallbackLanguages.contains(_selectedLanguage);

    try {
      await _speech.listen(
        onResult: _onSpeechResult,
        listenOptions: SpeechListenOptions(
          listenFor: const Duration(seconds: 60),
          pauseFor: const Duration(seconds: 5),
          localeId: localeId,
          listenMode: ListenMode.dictation,
          partialResults: true,
          cancelOnError: false,
          onDevice: preferOnDevice,
          autoPunctuation: true,
          enableHapticFeedback: false,
        ),
      );

      if (!_disposed && mounted && _captionsActive && !_isHoldingPause) {
        setState(() {
          _engineStatus = CaptionEngineStatus.live;
        });
      }
    } catch (e) {
      debugPrint('Speech listen failed: $e');
      if (preferOnDevice) {
        _onlineFallbackLanguages.add(_selectedLanguage);
        if (mounted) {
          setState(() {
            _statusHint =
                'Offline pack missing for ${_selectedLanguage.label}; using online recognition.';
          });
        }
      }
      _scheduleRestart(delay: _errorRestartDelay);
    } finally {
      _isStartingSession = false;
    }
  }

  void _onSpeechResult(SpeechRecognitionResult result) {
    if (_disposed || !mounted) {
      return;
    }

    final String words = result.recognizedWords.trim();
    if (words.isEmpty) {
      return;
    }

    _consecutiveErrors = 0;

    setState(() {
      if (result.finalResult) {
        _appendCommittedText(words);
        _livePartial = '';
      } else {
        _livePartial = words;
      }
      if (_captionsActive && !_isHoldingPause) {
        _engineStatus = CaptionEngineStatus.live;
      }
    });

    _scrollToBottom();
  }

  void _onSpeechStatus(String status) {
    if (_disposed || !mounted) {
      return;
    }

    if (status == 'listening') {
      if (_captionsActive && !_isHoldingPause) {
        setState(() {
          _engineStatus = CaptionEngineStatus.live;
        });
      }
      return;
    }

    if (status == 'notListening' || status == 'done') {
      _commitLivePartial();
      if (_captionsActive && !_isHoldingPause && !_isSwitchingLanguage) {
        _scheduleRestart(delay: _normalRestartDelay);
      } else if (!_captionsActive) {
        setState(() {
          _engineStatus = CaptionEngineStatus.stopped;
        });
      } else if (_isHoldingPause) {
        setState(() {
          _engineStatus = CaptionEngineStatus.paused;
        });
      }
    }
  }

  void _onSpeechError(SpeechRecognitionError error) {
    if (_disposed || !mounted) {
      return;
    }

    final String msg = error.errorMsg.toLowerCase();
    _commitLivePartial();

    final bool isSilenceOrNoMatch =
        msg.contains('no_match') || msg.contains('speech_timeout');
    final bool isOfflinePackMissing = msg.contains('language_unavailable') ||
        msg.contains('language_not_supported') ||
        msg.contains('not_available');
    final bool isPermissionError = msg.contains('permission');

    if (isPermissionError) {
      unawaited(_stopCaptions());
      setState(() {
        _micPermissionGranted = false;
        _statusHint =
            'Microphone permission denied. Please grant permission in Settings.';
      });
      return;
    }

    if (isOfflinePackMissing &&
        !_onlineFallbackLanguages.contains(_selectedLanguage)) {
      _onlineFallbackLanguages.add(_selectedLanguage);
      setState(() {
        _statusHint =
            'Offline pack not downloaded for ${_selectedLanguage.label}; switching to network recognizer.';
      });
      if (_captionsActive && !_isHoldingPause && !_isSwitchingLanguage) {
        _scheduleRestart(delay: _normalRestartDelay);
      }
      return;
    }

    if (!isSilenceOrNoMatch) {
      _consecutiveErrors += 1;
      if (_consecutiveErrors >= 3) {
        setState(() {
          _statusHint = 'Recognizer retrying (${error.errorMsg})...';
        });
      }
    } else {
      _consecutiveErrors = 0;
    }

    if (_captionsActive && !_isHoldingPause && !_isSwitchingLanguage) {
      final int delayMs = isSilenceOrNoMatch
          ? _normalRestartDelay.inMilliseconds
          : _errorRestartDelay.inMilliseconds;
      _scheduleRestart(delay: Duration(milliseconds: delayMs));
    }
  }

  void _scheduleRestart({required Duration delay}) {
    if (_disposed ||
        !_captionsActive ||
        _isHoldingPause ||
        _isSwitchingLanguage ||
        _isRestartPending) {
      return;
    }

    _isRestartPending = true;
    _restartTimer?.cancel();

    if (mounted) {
      setState(() {
        _engineStatus = CaptionEngineStatus.reconnecting;
      });
    }

    _restartTimer = Timer(delay, () {
      _isRestartPending = false;
      if (_disposed ||
          !_captionsActive ||
          _isHoldingPause ||
          _isSwitchingLanguage) {
        return;
      }
      unawaited(_restartSpeechSession());
    });
  }

  Future<void> _restartSpeechSession() async {
    try {
      if (_speech.isListening) {
        await _speech.stop();
      }
    } catch (e) {
      debugPrint('Speech stop before restart error: $e');
    }
    if (_disposed ||
        !_captionsActive ||
        _isHoldingPause ||
        _isSwitchingLanguage) {
      return;
    }
    await _startListenSession();
  }

  void _commitLivePartial() {
    final String pending = _livePartial.trim();
    if (pending.isEmpty) {
      return;
    }
    if (mounted) {
      setState(() {
        _appendCommittedText(pending);
        _livePartial = '';
      });
      _scrollToBottom();
    } else {
      _appendCommittedText(pending);
      _livePartial = '';
    }
  }

  void _appendCommittedText(String text) {
    final String trimmed = text.trim();
    if (trimmed.isEmpty) {
      return;
    }

    if (_committedEntries.isNotEmpty &&
        _committedEntries.last.text == trimmed &&
        _committedEntries.last.language == _selectedLanguage) {
      return;
    }

    _committedEntries.add(
      CaptionEntry(
        text: trimmed,
        language: _selectedLanguage,
        timestamp: DateTime.now(),
      ),
    );
  }

  Future<void> _switchLanguage(CaptionLanguage language) async {
    if (language == _selectedLanguage) {
      return;
    }

    _restartTimer?.cancel();
    _isRestartPending = false;
    _commitLivePartial();

    setState(() {
      _selectedLanguage = language;
      _onlineFallbackLanguages.remove(language);
      _statusHint = null;
      if (_captionsActive && !_isHoldingPause) {
        _engineStatus = CaptionEngineStatus.reconnecting;
      }
    });

    if (!_captionsActive || _isHoldingPause) {
      return;
    }

    _isSwitchingLanguage = true;
    try {
      await _stopSpeechEngine();
      await Future<void>.delayed(const Duration(milliseconds: 220));
    } finally {
      _isSwitchingLanguage = false;
    }

    if (!_disposed && _captionsActive && !_isHoldingPause) {
      await _startListenSession();
    }
  }

  void _onHoldToPauseDown(PointerDownEvent event) {
    _activeHoldPointers += 1;
    if (_isHoldingPause) {
      return;
    }

    _restartTimer?.cancel();
    _isRestartPending = false;
    _commitLivePartial();

    setState(() {
      _isHoldingPause = true;
      if (_captionsActive) {
        _engineStatus = CaptionEngineStatus.paused;
      }
    });

    if (_captionsActive) {
      unawaited(_stopSpeechEngine());
    }
  }

  void _onHoldToPauseUpOrCancel() {
    if (_activeHoldPointers > 0) {
      _activeHoldPointers -= 1;
    }
    if (_activeHoldPointers > 0 || !_isHoldingPause) {
      return;
    }

    setState(() {
      _isHoldingPause = false;
      if (_captionsActive) {
        _engineStatus = CaptionEngineStatus.reconnecting;
      }
    });

    if (_captionsActive) {
      _scheduleRestart(delay: const Duration(milliseconds: 200));
    }
  }

  void _decreaseFontSize() {
    setState(() {
      _fontSize = (_fontSize - _fontSizeStep).clamp(_minFontSize, _maxFontSize);
    });
  }

  void _increaseFontSize() {
    setState(() {
      _fontSize = (_fontSize + _fontSizeStep).clamp(_minFontSize, _maxFontSize);
    });
  }

  void _clearCaptions() {
    setState(() {
      _committedEntries.clear();
      _livePartial = '';
    });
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
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: _buildTopAppBar(),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            _buildLanguageBar(),
            _buildCallStatusBanner(),
            if (_statusHint != null) _buildHintBanner(_statusHint!),
            Expanded(child: _buildCaptionFeed()),
            _buildLivePartialCard(),
            _buildBottomControls(),
          ],
        ),
      ),
    );
  }

  PreferredSizeWidget _buildTopAppBar() {
    final (String label, Color color, IconData icon) = switch (_engineStatus) {
      CaptionEngineStatus.live => (
          'LIVE CAPTIONS',
          const Color(0xFF00E676),
          Icons.graphic_eq,
        ),
      CaptionEngineStatus.paused => (
          'PAUSED',
          const Color(0xFFFFC107),
          Icons.pause_circle_filled,
        ),
      CaptionEngineStatus.reconnecting => (
          'RECONNECTING...',
          const Color(0xFF40C4FF),
          Icons.sync,
        ),
      CaptionEngineStatus.stopped => (
          'READY',
          const Color(0xFF9E9E9E),
          Icons.mic_off,
        ),
    };

    const BoxConstraints compactConstraints = BoxConstraints(
      minWidth: 36,
      minHeight: 36,
    );

    return AppBar(
      automaticallyImplyLeading: false,
      titleSpacing: 8,
      title: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color, width: 1.5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.6,
                ),
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        IconButton(
          tooltip: _speakerphoneOn ? 'Speakerphone ON' : 'Speakerphone OFF',
          constraints: compactConstraints,
          padding: const EdgeInsets.all(6),
          onPressed: () => unawaited(_setSpeakerphone(!_speakerphoneOn)),
          icon: Icon(
            _speakerphoneOn ? Icons.volume_up : Icons.volume_off,
            color: _speakerphoneOn
                ? const Color(0xFF00E676)
                : const Color(0xFFBDBDBD),
            size: 22,
          ),
        ),
        IconButton(
          tooltip: 'Decrease text size',
          constraints: compactConstraints,
          padding: const EdgeInsets.all(4),
          onPressed: _fontSize > _minFontSize ? _decreaseFontSize : null,
          icon: const Icon(Icons.remove, size: 22),
        ),
        Center(
          child: Text(
            '${_fontSize.round()}',
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
        ),
        IconButton(
          tooltip: 'Increase text size',
          constraints: compactConstraints,
          padding: const EdgeInsets.all(4),
          onPressed: _fontSize < _maxFontSize ? _increaseFontSize : null,
          icon: const Icon(Icons.add, size: 22),
        ),
        IconButton(
          tooltip: 'Clear screen',
          constraints: compactConstraints,
          padding: const EdgeInsets.all(6),
          onPressed: (_committedEntries.isNotEmpty || _livePartial.isNotEmpty)
              ? _clearCaptions
              : null,
          icon: const Icon(Icons.delete_outline, size: 22),
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _buildLanguageBar() {
    return Container(
      width: double.infinity,
      color: const Color(0xFF0D0D0D),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
      child: Row(
        children: CaptionLanguage.values.map((CaptionLanguage language) {
          final bool selected = _selectedLanguage == language;
          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: ChoiceChip(
                selected: selected,
                showCheckmark: false,
                selectedColor: const Color(0xFF00E676),
                backgroundColor: const Color(0xFF1C1C1C),
                side: BorderSide(
                  color: selected
                      ? const Color(0xFF00E676)
                      : const Color(0xFF424242),
                  width: 1.5,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                labelPadding: const EdgeInsets.symmetric(vertical: 4),
                label: SizedBox(
                  width: double.infinity,
                  child: Text(
                    language.label,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: selected ? Colors.black : Colors.white,
                    ),
                  ),
                ),
                onSelected: (_) => unawaited(_switchLanguage(language)),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildCallStatusBanner() {
    final bool isIncoming = _callStatus == PhoneStateStatus.CALL_INCOMING;
    final bool isInCall = _callStatus == PhoneStateStatus.CALL_STARTED;
    final bool isEnded = _callStatus == PhoneStateStatus.CALL_ENDED;

    final Color bgColor;
    final Color borderColor;
    final IconData icon;
    final String title;
    final Color accentColor;

    if (isIncoming) {
      bgColor = _bannerPulseOn
          ? const Color(0xFF5A1600)
          : const Color(0xFF2B0A00);
      borderColor = _bannerPulseOn
          ? const Color(0xFFFFC107)
          : const Color(0xFFFF5252);
      icon = Icons.ring_volume;
      title = _callNumber != null
          ? 'INCOMING CALL: $_callNumber'
          : 'INCOMING CALL';
      accentColor = const Color(0xFFFFD54F);
    } else if (isInCall) {
      bgColor = const Color(0xFF082916);
      borderColor = const Color(0xFF00E676);
      icon = Icons.call;
      title = _callNumber != null
          ? 'CALL ACTIVE: $_callNumber'
          : 'CALL ACTIVE';
      accentColor = const Color(0xFF00E676);
    } else if (isEnded) {
      bgColor = const Color(0xFF1F1F1F);
      borderColor = const Color(0xFF757575);
      icon = Icons.call_end;
      title = 'Call ended — speakerphone off';
      accentColor = const Color(0xFFE0E0E0);
    } else {
      bgColor = const Color(0xFF121212);
      borderColor = const Color(0xFF2C2C2C);
      icon = Icons.phone_in_talk_outlined;
      title = 'Auto-start on phone calls';
      accentColor = _phonePermissionGranted
          ? const Color(0xFFE0E0E0)
          : const Color(0xFFFFB74D);
    }

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      margin: const EdgeInsets.fromLTRB(10, 6, 10, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor, width: isIncoming ? 2.5 : 1.5),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, color: accentColor, size: isIncoming ? 26 : 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: accentColor,
                    fontSize: isIncoming ? 16 : 13,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.3,
                  ),
                ),
                if (isIncoming || isInCall)
                  Text(
                    isIncoming
                        ? 'Vibration & flashlight alert active'
                        : (_speakerphoneOn
                            ? 'Speakerphone ON • Screen awake'
                            : 'Speakerphone OFF • Screen awake'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
              ],
            ),
          ),
          if (isIncoming)
            TextButton(
              onPressed: () => unawaited(_stopIncomingAlert()),
              style: TextButton.styleFrom(
                foregroundColor: Colors.black,
                backgroundColor: const Color(0xFFFFC107),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              ),
              child: const Text(
                'SILENCE',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
              ),
            )
          else
            Switch(
              value: _autoStartOnCalls,
              activeTrackColor: const Color(0xFF00E676),
              activeThumbColor: Colors.black,
              onChanged: (bool value) {
                setState(() {
                  _autoStartOnCalls = value;
                });
                if (value && !_phonePermissionGranted && Platform.isAndroid) {
                  unawaited(_requestStartupPermissions());
                }
              },
            ),
        ],
      ),
    );
  }

  Widget _buildHintBanner(String message) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(10, 2, 10, 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF2A2100),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFFFC107), width: 1),
      ),
      child: Row(
        children: <Widget>[
          const Icon(Icons.info_outline, color: Color(0xFFFFC107), size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: Color(0xFFFFE082),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (_micPermissionPermanentlyDenied)
            TextButton(
              onPressed: () => unawaited(openAppSettings()),
              child: const Text(
                'SETTINGS',
                style: TextStyle(
                  color: Color(0xFFFFC107),
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                ),
              ),
            )
          else
            IconButton(
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              padding: EdgeInsets.zero,
              icon: const Icon(Icons.close, color: Color(0xFFFFC107), size: 16),
              onPressed: () => setState(() => _statusHint = null),
            ),
        ],
      ),
    );
  }

  Widget _buildCaptionFeed() {
    if (_committedEntries.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            _captionsActive
                ? (_isHoldingPause
                    ? 'Paused while you speak.\nRelease button to resume.'
                    : 'Listening in ${_selectedLanguage.label}...\nSpoken words will appear here.')
                : 'Tap START CAPTIONS below\nor wait for an incoming call.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white54,
              fontSize: (_fontSize * 0.72).clamp(16.0, 26.0),
              height: 1.4,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      );
    }

    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      itemCount: _committedEntries.length,
      itemBuilder: (BuildContext context, int index) {
        final CaptionEntry entry = _committedEntries[index];
        final bool showLanguageTag = index == 0 ||
            _committedEntries[index - 1].language != entry.language;

        return Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (showLanguageTag)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    entry.language.label,
                    style: const TextStyle(
                      color: Color(0xFF00E676),
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
              SelectableText(
                entry.text,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: _fontSize,
                  height: 1.35,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildLivePartialCard() {
    final bool hasLiveText = _livePartial.trim().isNotEmpty;
    final String displayText;
    final Color textColor;

    if (_isHoldingPause) {
      displayText = 'PAUSED — YOU ARE SPEAKING';
      textColor = const Color(0xFFFFD54F);
    } else if (hasLiveText) {
      displayText = _livePartial;
      textColor = const Color(0xFFCCFFE5);
    } else if (_engineStatus == CaptionEngineStatus.reconnecting) {
      displayText = 'Reconnecting recognizer...';
      textColor = const Color(0xFF80D8FF);
    } else if (_captionsActive) {
      displayText = 'Listening (${_selectedLanguage.label})...';
      textColor = const Color(0xFF69F0AE);
    } else {
      displayText = 'Captions stopped';
      textColor = Colors.white54;
    }

    final Color borderColor = _isHoldingPause
        ? const Color(0xFFFFC107)
        : (_captionsActive
            ? const Color(0xFF00E676)
            : const Color(0xFF333333));

    final Color fillColor = _isHoldingPause
        ? const Color(0xFF261D00)
        : (_captionsActive
            ? const Color(0xFF062412)
            : const Color(0xFF101010));

    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 84, maxHeight: 190),
      margin: const EdgeInsets.fromLTRB(10, 4, 10, 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 2.5),
      ),
      child: SingleChildScrollView(
        reverse: true,
        child: Text(
          displayText,
          style: TextStyle(
            color: textColor,
            fontSize: hasLiveText
                ? _fontSize
                : (_fontSize * 0.72).clamp(16.0, 24.0),
            height: 1.32,
            fontWeight: hasLiveText ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildBottomControls() {
    return Container(
      color: const Color(0xFF0A0A0A),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Listener(
            onPointerDown: _onHoldToPauseDown,
            onPointerUp: (_) => _onHoldToPauseUpOrCancel(),
            onPointerCancel: (_) => _onHoldToPauseUpOrCancel(),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 100),
              width: double.infinity,
              height: 68,
              decoration: BoxDecoration(
                color: _isHoldingPause
                    ? const Color(0xFFFFC107)
                    : const Color(0xFF262626),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: _isHoldingPause
                      ? const Color(0xFFFFE082)
                      : const Color(0xFFFFC107),
                  width: 2.2,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    _isHoldingPause
                        ? Icons.record_voice_over
                        : Icons.pan_tool_rounded,
                    size: 28,
                    color: _isHoldingPause
                        ? Colors.black
                        : const Color(0xFFFFC107),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      _isHoldingPause
                          ? "I'M SPEAKING — PAUSED (RELEASE TO RESUME)"
                          : "I'M SPEAKING — HOLD TO PAUSE",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.4,
                        color: _isHoldingPause ? Colors.black : Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 58,
            child: ElevatedButton.icon(
              onPressed: () => unawaited(_toggleCaptions()),
              style: ElevatedButton.styleFrom(
                backgroundColor: _captionsActive
                    ? const Color(0xFFD32F2F)
                    : const Color(0xFF00E676),
                foregroundColor:
                    _captionsActive ? Colors.white : Colors.black,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              icon: Icon(
                _captionsActive ? Icons.stop_circle : Icons.mic,
                size: 26,
              ),
              label: Text(
                _captionsActive ? 'STOP CAPTIONS' : 'START CAPTIONS',
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.6,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
