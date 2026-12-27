final _pureOtpPattern = RegExp(r'^\d{4,8}$');
final _splitOtpPattern = RegExp(r'^\d{2,4}[\s-]\d{2,4}$');
final _digitTokenPattern = RegExp(r'(?<!\d)\d{4,8}(?!\d)');

const _otpKeywords = <String>[
  '验证码',
  '校验码',
  '动态码',
  '安全码',
  '登录码',
  '确认码',
  'otp',
  'verification code',
  'security code',
  'passcode',
  'one-time',
  '2fa',
  'auth code',
  'login code',
  'pin code',
];

/// Detects one-time verification codes (OTPs) so they are never persisted
/// into clipboard history.
bool isOneTimeVerificationCode(String rawText) {
  final trimmed = rawText.trim();
  if (trimmed.isEmpty) {
    return false;
  }
  if (_pureOtpPattern.hasMatch(trimmed)) {
    return true;
  }
  if (_splitOtpPattern.hasMatch(trimmed)) {
    final digitsOnly = trimmed.replaceAll(RegExp(r'[\s-]'), '');
    if (digitsOnly.length >= 4 && digitsOnly.length <= 8) {
      return true;
    }
  }
  if (trimmed.length <= 140 && _digitTokenPattern.hasMatch(trimmed)) {
    final lower = trimmed.toLowerCase();
    for (final keyword in _otpKeywords) {
      if (lower.contains(keyword)) {
        return true;
      }
    }
  }
  return false;
}

/// Decides whether copied clipboard content may be transmitted to paired peers.
/// Password-manager sensitive items are blocked unless [syncPasswords] is enabled.
bool shouldSyncClipboardContent({
  required String text,
  required bool isSensitive,
  required bool syncPasswords,
}) {
  if (text.trim().isEmpty) {
    return false;
  }
  if (isSensitive && !syncPasswords) {
    return false;
  }
  return true;
}

/// Decides whether clipboard content may be written into encrypted local history.
/// One-time verification codes and sensitive passwords NEVER enter history.
bool shouldSaveToClipboardHistory({
  required String text,
  required bool isSensitive,
  required bool historyEnabled,
}) {
  if (!historyEnabled) {
    return false;
  }
  if (text.trim().isEmpty) {
    return false;
  }
  if (isSensitive) {
    return false;
  }
  if (isOneTimeVerificationCode(text)) {
    return false;
  }
  return true;
}
