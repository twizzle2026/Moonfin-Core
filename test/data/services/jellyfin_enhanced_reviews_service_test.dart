import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moonfin/data/services/jellyfin_enhanced_reviews_service.dart';
import 'package:server_core/server_core.dart';

import '../../support/achievement_plugin_fake.dart';

/// Answers the Jellyfin Enhanced routes the way the plugin does: camelCase
/// properties, one review per user per title.
class _ReviewsPluginAdapter implements HttpClientAdapter {
  final List<String> requests = [];
  bool pluginMissing = false;
  bool userReviewsOn = true;
  bool failWrites = false;
  Object? lastBody;

  final Map<String, Map<String, dynamic>> reviews = {
    'movie:603': {
      'userId': 'f00dfeedf00dfeedf00dfeedf00dfeed',
      'userName': 'Ada',
      'tmdbId': '603',
      'mediaType': 'movie',
      'content': 'Still holds up.',
      'rating': 4.5,
      'createdAt': '2026-11-01T10:00:00.0000000Z',
      'updatedAt': '2026-11-02T10:00:00.0000000Z',
    },
  };

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.uri.path;
    requests.add('${options.method} $path');
    if (pluginMissing) return _json(404, {'message': 'Not Found'});

    if (path == '/JellyfinEnhanced/public-config') {
      return _json(200, {'ShowUserReviews': userReviewsOn});
    }

    final match = RegExp(
      r'^/JellyfinEnhanced/reviews/(movie|tv)/([\d:se]+)$',
    ).firstMatch(path);
    if (match == null) return _json(404, {'message': 'Not Found'});
    final key = '${match[1]}:${match[2]}';

    switch (options.method) {
      case 'GET':
        return _json(200, {
          'reviews': [?reviews[key]],
        });
      case 'POST':
        if (failWrites) return _json(500, {'success': false});
        lastBody = options.data;
        final body = options.data as Map;
        reviews[key] = {
          'userId': 'user1',
          'userName': 'Me',
          'content': body['content'],
          'rating': body['rating'],
          'createdAt': '2026-11-24T10:00:00Z',
        };
        return _json(200, {'success': true});
      case 'DELETE':
        if (failWrites) return _json(500, {'success': false});
        reviews.remove(key);
        return _json(200, {'success': true});
    }
    return _json(405, {});
  }

  ResponseBody _json(int status, Object body) => ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}

void main() {
  late _ReviewsPluginAdapter adapter;
  late JellyfinEnhancedReviewsService service;

  setUp(() {
    adapter = _ReviewsPluginAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    service = JellyfinEnhancedReviewsService(dio: dio);
  });

  group('availability', () {
    test('a Jellyfin server with user reviews on offers them', () async {
      final client = buildAchievementClient();
      expect(await service.refreshAvailability(client), isTrue);
      expect(service.available, isTrue);
    });

    test('reviews turned off in the plugin are not offered', () async {
      adapter.userReviewsOn = false;
      expect(
        await service.refreshAvailability(buildAchievementClient()),
        isFalse,
      );
    });

    test('a server without the plugin is not offered them', () async {
      adapter.pluginMissing = true;
      expect(
        await service.refreshAvailability(buildAchievementClient()),
        isFalse,
      );
    });

    test('an Emby server is never asked', () async {
      final client = buildAchievementClient(serverType: ServerType.emby);
      expect(await service.refreshAvailability(client), isFalse);
      expect(adapter.requests, isEmpty);
    });

    test('reset hides them again', () async {
      await service.refreshAvailability(buildAchievementClient());
      service.reset();
      expect(service.available, isFalse);
    });
  });

  group('reading', () {
    test('a title\'s reviews come back with their five-star rating', () async {
      final reviews = await service.getReviews(
        buildAchievementClient(),
        mediaType: 'movie',
        tmdbKey: '603',
      );
      expect(reviews, hasLength(1));
      final review = reviews!.single;
      expect(review.userName, 'Ada');
      expect(review.rating, 4.5);
      expect(review.content, 'Still holds up.');
      expect(review.updatedAt, DateTime.utc(2026, 11, 2, 10));
      expect(adapter.requests.last, 'GET /JellyfinEnhanced/reviews/movie/603');
    });

    test('a failed read is null, not an empty list', () async {
      adapter.pluginMissing = true;
      expect(
        await service.getReviews(
          buildAchievementClient(),
          mediaType: 'movie',
          tmdbKey: '603',
        ),
        isNull,
      );
    });
  });

  group('writing', () {
    test('saving sends the trimmed text and the rating', () async {
      final client = buildAchievementClient();
      await service.saveReview(
        client,
        mediaType: 'tv',
        tmdbKey: '1399',
        content: '  Great show.  ',
        rating: 3.5,
      );
      expect(adapter.lastBody, {'content': 'Great show.', 'rating': 3.5});
      final reviews = await service.getReviews(
        client,
        mediaType: 'tv',
        tmdbKey: '1399',
      );
      expect(reviews!.single.content, 'Great show.');
    });

    test('a refused save throws', () async {
      adapter.failWrites = true;
      expect(
        () => service.saveReview(
          buildAchievementClient(),
          mediaType: 'movie',
          tmdbKey: '603',
          content: 'x',
        ),
        throwsA(isA<DioException>()),
      );
    });

    test('deleting removes the review', () async {
      final client = buildAchievementClient();
      await service.deleteReview(client, mediaType: 'movie', tmdbKey: '603');
      expect(
        await service.getReviews(client, mediaType: 'movie', tmdbKey: '603'),
        isEmpty,
      );
    });
  });

  group('parseServerReviews', () {
    test('a review with neither text nor rating is left out', () {
      final reviews = parseServerReviews({
        'reviews': [
          {'userId': 'a', 'userName': 'A', 'content': '  ', 'rating': 0},
          {'userId': 'b', 'userName': 'B', 'content': '', 'rating': 2},
          {'userId': 'c', 'userName': '', 'content': 'Text only'},
          {'userName': 'No id', 'content': 'Dropped'},
        ],
      });
      expect(reviews.map((r) => r.userId), ['b', 'c']);
      expect(reviews.last.rating, isNull);
      // A user the server couldn't name still gets something to show.
      expect(reviews.last.userName, 'c');
    });

    test('anything but a review list is no reviews', () {
      expect(parseServerReviews('nope'), isEmpty);
      expect(parseServerReviews({'reviews': 'nope'}), isEmpty);
    });
  });

  test('serverReviewTarget keys movies and shows by TMDB id', () {
    expect(serverReviewTarget(type: 'Movie', tmdbId: '603'), (
      mediaType: 'movie',
      tmdbKey: '603',
    ));
    expect(serverReviewTarget(type: 'Series', tmdbId: '1399'), (
      mediaType: 'tv',
      tmdbKey: '1399',
    ));
    expect(serverReviewTarget(type: 'Episode', tmdbId: '1399'), isNull);
    expect(serverReviewTarget(type: 'Movie', tmdbId: null), isNull);
    expect(serverReviewTarget(type: 'Movie', tmdbId: '../x'), isNull);
  });

  test('isOwnServerReview ignores dashes and case', () {
    final review = parseServerReviews({
      'reviews': [
        {'userId': 'F00DFEEDF00DFEEDF00DFEEDF00DFEED', 'content': 'x'},
      ],
    }).single;
    expect(
      isOwnServerReview(review, 'f00dfeed-f00d-feed-f00d-feedf00dfeed'),
      isTrue,
    );
    expect(isOwnServerReview(review, 'someone-else'), isFalse);
    expect(isOwnServerReview(review, null), isFalse);
  });
}
