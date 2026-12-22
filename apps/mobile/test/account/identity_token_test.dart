import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:trimmy/account/identity_token.dart';

const alice = 'did:privy:alice', bob = 'did:privy:bob';
final start = DateTime.utc(2026, 12, 22, 12);

String jwt(Map<String, Object?> claims) {
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${part({'alg': 'ES256', 'typ': 'JWT'})}.${part(claims)}.c2ln';
}

String identity(DateTime issued, {String subject = alice}) => jwt({
  'sub': subject,
  'linked_accounts': '[]',
  'iat': issued.millisecondsSinceEpoch ~/ 1000,
  'exp': issued.millisecondsSinceEpoch ~/ 1000 + 3600,
});

void main() {
  late DateTime now;
  late IdentityTokenSource source;
  late int refreshes;
  Future<String?> Function() answer(String? token) => () async {
    refreshes++;
    return token;
  };

  setUp(() {
    now = start;
    refreshes = 0;
    source = IdentityTokenSource(now: () => now);
  });

  test('a recent identity token is used as it is', () async {
    final held = identity(start);
    now = start.add(const Duration(minutes: 7));
    expect(
      await source.read(subject: alice, held: held, refresh: answer(null)),
      held,
    );
    expect(refreshes, 0);
  });

  test('one older than eight minutes, or missing, is refreshed', () async {
    now = start.add(const Duration(minutes: 9));
    final fresh = identity(now);
    expect(
      await source.read(
        subject: alice,
        held: identity(start),
        refresh: answer(fresh),
      ),
      fresh,
    );
    // The newer token is kept even while the SDK still holds the old one.
    expect(
      await source.read(
        subject: alice,
        held: identity(start),
        refresh: answer(null),
      ),
      fresh,
    );
    expect(refreshes, 1);
  });

  test('an access token is never handed out, held or refreshed', () async {
    final access = jwt({
      'sub': alice,
      'sid': 'session',
      'iat': start.millisecondsSinceEpoch ~/ 1000,
      'exp': start.millisecondsSinceEpoch ~/ 1000 + 3600,
    });
    expect(IdentityTokenClaims.read(access), isNull);
    expect(
      await source.read(subject: alice, held: access, refresh: answer(access)),
      isNull,
    );
  });

  test("another user's token is never handed out", () async {
    expect(
      await source.read(
        subject: alice,
        held: identity(start, subject: bob),
        refresh: answer(identity(start, subject: bob)),
      ),
      isNull,
    );
  });

  test(
    'an unreachable provider keeps an unexpired token, never an old one',
    () async {
      final held = identity(start);
      now = start.add(const Duration(minutes: 30));
      expect(
        await source.read(
          subject: alice,
          held: held,
          refresh: () async => throw StateError('offline'),
        ),
        held,
      );
      now = start.add(const Duration(minutes: 61));
      expect(
        await source.read(subject: alice, held: held, refresh: answer(null)),
        isNull,
      );
    },
  );

  test(
    'requests at once share one refresh, and refreshes are spaced',
    () async {
      now = start.add(const Duration(minutes: 10));
      final held = identity(start), gate = Completer<String?>();
      Future<String?> slow() {
        refreshes++;
        return gate.future;
      }

      final first = source.read(subject: alice, held: held, refresh: slow);
      final second = source.read(subject: alice, held: held, refresh: slow);
      await Future<void>.delayed(Duration.zero);
      gate.complete(null);
      expect(await Future.wait([first, second]), [held, held]);
      expect(refreshes, 1);
      // Still old, but asked a moment ago.
      await source.read(subject: alice, held: held, refresh: slow);
      expect(refreshes, 1);
      now = now.add(const Duration(seconds: 31));
      await source.read(subject: alice, held: held, refresh: answer(null));
      expect(refreshes, 2);
    },
  );
}
