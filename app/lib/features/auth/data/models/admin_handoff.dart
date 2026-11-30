/// 后端签发的手机端一次性管理后台登录票据。
class AdminHandoffTicket {
  final String ticket;
  final int expiresInMs;
  final String origin;

  const AdminHandoffTicket({
    required this.ticket,
    required this.expiresInMs,
    required this.origin,
  });

  factory AdminHandoffTicket.fromJson(Map<String, dynamic> json) {
    final ticket = json['ticket'];
    final expiresInMs = json['expiresInMs'];
    final origin = json['origin'];
    if (ticket is! String ||
        ticket.trim().isEmpty ||
        origin is! String ||
        origin.trim().isEmpty) {
      throw const FormatException('后台登录票据格式异常');
    }
    return AdminHandoffTicket(
      ticket: ticket.trim(),
      expiresInMs: expiresInMs is num ? expiresInMs.toInt() : 60000,
      origin: origin.trim(),
    );
  }
}

/// 严格校验手机一键登录目标 URL，防止开放重定向或钓鱼跳转。
///
/// 仅允许拼装官方 HTTPS 管理后台同源地址：`<officialOrigin>/admin/#handoff=<ticket>`。
class AdminHandoffUri {
  static const String defaultOfficialOrigin = 'https://fireman119.xyz';
  static final RegExp _ticketPattern = RegExp(r'^[A-Za-z0-9_-]{32,128}$');

  static Uri? build({
    required String ticket,
    required String origin,
    String allowedOrigin = defaultOfficialOrigin,
  }) {
    if (!_ticketPattern.hasMatch(ticket)) return null;
    final expected = _normalizeOfficialHttpsOrigin(allowedOrigin);
    final actual = _normalizeOfficialHttpsOrigin(origin);
    if (expected == null || actual == null || actual != expected) {
      return null;
    }
    return Uri.parse('$expected/admin/#handoff=$ticket');
  }

  static String? _normalizeOfficialHttpsOrigin(String raw) {
    final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.scheme != 'https') return null;
    if (uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
    if (uri.path.isNotEmpty || uri.hasQuery || uri.hasFragment) return null;
    if (uri.hasPort) return null;
    final canonical = 'https://${uri.host.toLowerCase()}';
    if (trimmed.toLowerCase() != canonical) return null;
    return canonical;
  }
}
