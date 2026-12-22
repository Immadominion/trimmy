import 'dart:convert';

/// Which Privy token may leave this phone for Trimmy's API.
///
/// A Privy access token can be exchanged for a key that signs from its user's
/// wallet, so it goes to Privy and nowhere else. The API is sent the identity
/// token instead: it says who the user is and which accounts are linked, and it
/// cannot sign anything. The web app follows the same rules (identity-token.ts).
class IdentityTokenClaims {
  const IdentityTokenClaims._(this.subject, this.issuedAt, this.expiresAt);
  final String subject;

  /// Unix seconds.
  final int issuedAt, expiresAt;

  /// The claims this phone needs, read without trusting them: the API verifies
  /// the signature. Null for anything that is not an identity token.
  static IdentityTokenClaims? read(String? token) {
    if (token == null || token.length > 8185) return null;
    final compact = RegExp(r'[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+');
    if (compact.stringMatch(token) != token) return null;
    try {
      final claims = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(token.split('.')[1]))),
      );
      if (claims is! Map<String, dynamic>) return null;
      final subject = claims['sub'], iat = claims['iat'], exp = claims['exp'];
      // Only an identity token states linked accounts. An access token never
      // passes here.
      if (claims['linked_accounts'] is! String ||
          subject is! String ||
          iat is! int ||
          exp is! int ||
          exp <= iat) {
        return null;
      }
      return IdentityTokenClaims._(subject, iat, exp);
    } catch (_) {
      return null;
    }
  }
}

/// Hands out the user's current identity token, asking Privy for a new one only
/// when it is due. Nothing is stored beyond this object.
class IdentityTokenSource {
  IdentityTokenSource({DateTime Function()? now}) : _now = now ?? DateTime.now;

  /// Refreshed after this long, so what it says about linked accounts stays
  /// recent.
  static const refreshAfter = Duration(minutes: 8);
  static const expiryMargin = Duration(minutes: 1);

  /// A phone clock that is wrong must not turn every request into a Privy
  /// request.
  static const refreshInterval = Duration(seconds: 30);

  final DateTime Function() _now;
  String? _latest;
  Future<String?>? _refreshing;
  DateTime? _refreshedAt;

  /// [held] is the token the SDK holds now; it may be older than one fetched
  /// here. [refresh] asks Privy for a new one.
  Future<String?> read({
    required String subject,
    required String? held,
    required Future<String?> Function() refresh,
  }) async {
    final current = _newest(subject, held);
    final claims = IdentityTokenClaims.read(current);
    final now = _now(), seconds = now.millisecondsSinceEpoch ~/ 1000;
    final usable = claims != null && seconds < claims.expiresAt;
    if (claims != null &&
        seconds < claims.expiresAt - expiryMargin.inSeconds &&
        seconds - claims.issuedAt < refreshAfter.inSeconds) {
      return current;
    }
    final last = _refreshedAt;
    if (usable &&
        _refreshing == null &&
        last != null &&
        now.difference(last).abs() < refreshInterval) {
      return current;
    }
    final fresh = await _refreshOnce(refresh);
    if (IdentityTokenClaims.read(fresh)?.subject == subject) return fresh;
    // Privy could not be reached: a token that has not expired still says who
    // this is.
    return usable ? current : null;
  }

  String? _newest(String subject, String? held) {
    String? best;
    var issuedAt = 0;
    for (final token in [held, _latest]) {
      final claims = IdentityTokenClaims.read(token);
      if (claims != null &&
          claims.subject == subject &&
          (best == null || claims.issuedAt > issuedAt)) {
        best = token;
        issuedAt = claims.issuedAt;
      }
    }
    return best;
  }

  Future<String?> _refreshOnce(Future<String?> Function() refresh) =>
      _refreshing ??= () async {
        try {
          final token = await refresh();
          if (IdentityTokenClaims.read(token) != null) _latest = token;
          return token;
        } catch (_) {
          return null;
        } finally {
          _refreshedAt = _now();
          _refreshing = null;
        }
      }();
}
