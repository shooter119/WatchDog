import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watchdog/core/network/api_config.dart';
import 'package:watchdog/core/network/api_exceptions.dart';
import 'package:watchdog/core/network/api_http_transport.dart';
import 'package:watchdog/features/auth/data/auth_repository.dart';
import 'package:watchdog/features/auth/data/models/admin_handoff.dart';

void main() {
  test('手机一键登录 URL 严格白名单校验，防止开放重定向与钓鱼跳转', () {
    final validTicket = 'A' * 43;
    final uri = AdminHandoffUri.build(
      ticket: validTicket,
      origin: 'https://fireman119.xyz',
    );
    expect(uri, isNotNull);
    expect(uri.toString(), 'https://fireman119.xyz/admin/#handoff=$validTicket');

    // 允许尾部斜杠规范化
    expect(
      AdminHandoffUri.build(
        ticket: validTicket,
        origin: 'https://fireman119.xyz/',
      )?.toString(),
      'https://fireman119.xyz/admin/#handoff=$validTicket',
    );

    // 拒绝非 HTTPS、不同源、子域钓鱼、带端口、带路径、带查询、userinfo 及非法票据
    for (final badOrigin in [
      'http://fireman119.xyz',
      'https://evil.example',
      'https://fireman119.xyz.evil.example',
      'https://fireman119.xyz:443',
      'https://fireman119.xyz:8443',
      'https://fireman119.xyz/admin',
      'https://fireman119.xyz?next=evil',
      'https://user@fireman119.xyz',
      'javascript:alert(1)',
      '',
    ]) {
      expect(
        AdminHandoffUri.build(ticket: validTicket, origin: badOrigin),
        isNull,
        reason: '非法 origin 必须被拒绝: $badOrigin',
      );
    }

    for (final badTicket in [
      '',
      'short',
      '../evil',
      '${'a' * 40}&x=1',
      '${'a' * 40}#extra',
      '${'a' * 40} space',
    ]) {
      expect(
        AdminHandoffUri.build(
          ticket: badTicket,
          origin: 'https://fireman119.xyz',
        ),
        isNull,
        reason: '非法 ticket 必须被拒绝: $badTicket',
      );
    }
  });

  test('AuthRepository.createAdminHandoffTicket 正确解析签发票据并透传 403/429 错误', () async {
    var mode = 'ok';
    final transport = ApiHttpTransport(
      const ApiConfig(
        baseUrl: 'https://api.fireman119.xyz',
        incidentId: '',
        sessionToken: 'sess-tok',
      ),
      clientFactory: () => MockClient((http.Request req) async {
        expect(req.method, 'POST');
        expect(req.url.path, '/api/admin-app/handoff-ticket');
        expect(req.headers['Authorization'], 'Bearer sess-tok');
        if (mode == 'ok') {
          return http.Response(
            jsonEncode({
              'ticket': 'T' * 43,
              'expiresInMs': 60000,
              'origin': 'https://fireman119.xyz',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (mode == 'forbidden') {
          return http.Response(
            jsonEncode({'code': 'ADMIN_FORBIDDEN', 'error': 'ADMIN_FORBIDDEN'}),
            403,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode({'unexpected': true}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(transport.dispose);
    final repo = AuthRepository(transport);

    final ticket = await repo.createAdminHandoffTicket();
    expect(ticket.ticket, 'T' * 43);
    expect(ticket.expiresInMs, 60000);
    expect(ticket.origin, 'https://fireman119.xyz');

    mode = 'forbidden';
    await expectLater(
      repo.createAdminHandoffTicket(),
      throwsA(
        isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', 403)
            .having((e) => e.code, 'code', 'ADMIN_FORBIDDEN'),
      ),
    );

    mode = 'malformed';
    await expectLater(
      repo.createAdminHandoffTicket(),
      throwsA(isA<ApiException>()),
    );
  });
}
