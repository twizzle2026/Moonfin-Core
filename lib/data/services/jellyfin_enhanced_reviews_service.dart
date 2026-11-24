import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:server_core/server_core.dart';

/// A review someone on this server left through the Jellyfin Enhanced plugin.
/// [rating] is out of five, in half stars, and null when they only wrote text.
typedef ServerReview = ({
  String userId,
  String userName,
  double? rating,
  String content,
  DateTime? createdAt,
  DateTime? updatedAt,
});

/// The longest review text the plugin accepts.
const serverReviewMaxLength = 2000;

/// Jellyfin ids come back with and without dashes depending on the route, so
/// two ids are compared in one form.
String _normalizedId(String id) => id.replaceAll('-', '').toLowerCase();

/// Whether [review] was written by the user with [userId].
bool isOwnServerReview(ServerReview review, String? userId) =>
    userId != null &&
    userId.isNotEmpty &&
    _normalizedId(review.userId) == _normalizedId(userId);

/// The reviews in a `GET reviews/{mediaType}/{tmdbKey}` answer. A review needs
/// a rating or some text, so one with neither is left out.
@visibleForTesting
List<ServerReview> parseServerReviews(dynamic response) {
  final list = response is Map ? response['reviews'] : null;
  if (list is! List) return const [];
  final reviews = <ServerReview>[];
  for (final r in list) {
    if (r is! Map || r['userId'] is! String) continue;
    final content = r['content'] is String ? (r['content'] as String).trim() : '';
    final rating = r['rating'] is num ? (r['rating'] as num).toDouble() : null;
    final rated = rating != null && rating.isFinite && rating > 0;
    if (content.isEmpty && !rated) continue;
    final userId = r['userId'] as String;
    final userName = r['userName'] is String ? r['userName'] as String : '';
    reviews.add((
      userId: userId,
      userName: userName.isEmpty ? userId : userName,
      rating: rated ? rating : null,
      content: content,
      createdAt: r['createdAt'] is String
          ? DateTime.tryParse(r['createdAt'] as String)
          : null,
      updatedAt: r['updatedAt'] is String
          ? DateTime.tryParse(r['updatedAt'] as String)
          : null,
    ));
  }
  return reviews;
}

/// Where the plugin files a movie's or show's reviews: `movie` or `tv`, and
/// the TMDB id. The plugin can also key seasons and episodes, which the
/// details screen doesn't show reviews for. Null when the item can't be keyed.
({String mediaType, String tmdbKey})? serverReviewTarget({
  required String type,
  String? tmdbId,
}) {
  if (tmdbId == null || !RegExp(r'^\d+$').hasMatch(tmdbId)) return null;
  return switch (type) {
    'Movie' => (mediaType: 'movie', tmdbKey: tmdbId),
    'Series' => (mediaType: 'tv', tmdbKey: tmdbId),
    _ => null,
  };
}

/// Reads and writes the user reviews of the Jellyfin Enhanced plugin.
///
/// The plugin keeps a review per user per title, keyed by TMDB id, and shows
/// them under the title in jellyfin-web. Its routes are plain HTTP, which is
/// what this calls so the reviews can be read and written natively.
class JellyfinEnhancedReviewsService extends ChangeNotifier {
  static const String _root = 'JellyfinEnhanced';

  final Dio _dio;

  JellyfinEnhancedReviewsService({@visibleForTesting Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 15),
            ),
          ) {
    if (dio == null) {
      configureServerDio(_dio);
      _dio.interceptors.add(redirectInterceptor(_dio));
    }
  }

  bool _available = false;

  /// Whether the plugin answered on this server with user reviews turned on.
  /// False until a probe succeeds, so nothing shows on a server without it.
  bool get available => _available;

  String _base(MediaServerClient client) =>
      client.baseUrl.replaceAll(RegExp(r'/+$'), '');

  Map<String, String>? _authHeaders(MediaServerClient client) {
    final token = client.accessToken;
    if (token == null || token.isEmpty) return null;
    return {
      'Authorization': buildServerAuthorizationHeader(
        scheme: 'MediaBrowser',
        deviceInfo: client.deviceInfo,
        accessToken: token,
      ),
    };
  }

  /// Hides the reviews again when a session ends.
  void reset() {
    if (!_available) return;
    _available = false;
    notifyListeners();
  }

  /// Probes the server and records whether user reviews are on there.
  Future<bool> refreshAvailability(MediaServerClient client) async {
    final probed = await _probe(client);
    if (probed != _available) {
      _available = probed;
      notifyListeners();
    }
    return probed;
  }

  Future<bool> _probe(MediaServerClient client) async {
    // It's a Jellyfin plugin, so no other server carries it.
    if (client.serverType != ServerType.jellyfin) return false;
    try {
      // public-config needs no token. A server without the plugin has no such
      // route and answers 404.
      final response = await _dio.get<dynamic>(
        '${_base(client)}/$_root/public-config',
      );
      final config = response.data;
      final enabled = config is Map && config['ShowUserReviews'] == true;
      debugPrint(
        '[JellyfinEnhancedReviews] probed ${_base(client)}, user reviews '
        '${enabled ? "are on" : "are off"}',
      );
      return enabled;
    } catch (e) {
      final status = e is DioException ? e.response?.statusCode : null;
      if (status != 404) debugPrint('[JellyfinEnhancedReviews] probe failed: $e');
      return false;
    }
  }

  /// Everyone's reviews of a title that this user may see. [mediaType] is
  /// `movie` or `tv`. Null when the plugin call fails.
  Future<List<ServerReview>?> getReviews(
    MediaServerClient client, {
    required String mediaType,
    required String tmdbKey,
  }) async {
    final headers = _authHeaders(client);
    if (headers == null) return null;
    try {
      final response = await _dio.get<dynamic>(
        '${_base(client)}/$_root/reviews/$mediaType/$tmdbKey',
        options: Options(headers: headers),
      );
      return parseServerReviews(response.data);
    } catch (e) {
      debugPrint('[JellyfinEnhancedReviews] reviews fetch failed: $e');
      return null;
    }
  }

  /// Saves this user's review of a title, replacing any they wrote before.
  /// Throws when the plugin refuses it.
  Future<void> saveReview(
    MediaServerClient client, {
    required String mediaType,
    required String tmdbKey,
    required String content,
    double? rating,
  }) async {
    final headers = _authHeaders(client);
    if (headers == null) throw StateError('not signed in');
    await _dio.post<dynamic>(
      '${_base(client)}/$_root/reviews/$mediaType/$tmdbKey',
      data: {'content': content.trim(), 'rating': rating},
      options: Options(headers: headers),
    );
  }

  /// Deletes this user's review of a title. Throws when the plugin refuses.
  Future<void> deleteReview(
    MediaServerClient client, {
    required String mediaType,
    required String tmdbKey,
  }) async {
    final headers = _authHeaders(client);
    if (headers == null) throw StateError('not signed in');
    await _dio.delete<dynamic>(
      '${_base(client)}/$_root/reviews/$mediaType/$tmdbKey',
      options: Options(headers: headers),
    );
  }

  @override
  void dispose() {
    _dio.close(force: true);
    super.dispose();
  }
}
