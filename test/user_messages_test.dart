import 'dart:convert';

import 'package:flutter_front_end/app/network/api_client.dart';
import 'package:flutter_front_end/model/data_sources/marketplace_remote_data_source.dart';
import 'package:flutter_front_end/model/exceptions/data_exceptions.dart';
import 'package:flutter_front_end/model/repositories/impl/marketplace_repositories_impl.dart' show guardRequest;
import 'package:flutter_front_end/model/rules/api_validation_messages.dart';
import 'package:flutter_front_end/model/rules/user_messages.dart';
import 'package:flutter_front_end/model/services/biometric_auth_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('UserMessages.forApiError never shows the server\'s own text', () {
    test('route that does not exist (what the Seller Profile showed)', () {
      final text = UserMessages.forApiError(404, 'Cannot GET /ratings/user/ae974ace-7898-4727-97c1-432e6977ba2e');
      expect(text, UserMessages.generic);
    });

    test('ids and field names from the server are hidden', () {
      expect(UserMessages.forApiError(404, 'Material 3f2a1c9e-0000-4000-8000-000000000000 not found'),
          UserMessages.generic);
      expect(UserMessages.forApiError(400, 'chatRoomId is required'), ApiValidationMessages.generic);
      expect(UserMessages.forApiError(400, 'price must be a positive number'), ApiValidationMessages.generic);
      expect(UserMessages.forApiError(400, 'lat and lng must be sent together'), ApiValidationMessages.generic);
      expect(UserMessages.forApiError(403, 'Admin access required'), UserMessages.notAllowed);
      expect(UserMessages.forApiError(409, 'This clientId is already used by another listing'), UserMessages.generic);
    });

    test('kind of error when the message is not one we know', () {
      expect(UserMessages.forApiError(401, 'Invalid or expired token'), UserMessages.sessionExpired);
      expect(UserMessages.forApiError(413, 'request entity too large'), UserMessages.photoTooLarge);
      expect(UserMessages.forApiError(500, 'Internal server error'), temporarilyUnavailableMessage);
      expect(UserMessages.forApiError(429, 'ThrottlerException: Too Many Requests'), temporarilyUnavailableMessage);
      expect(UserMessages.forApiError(418, ''), UserMessages.generic);
    });

    test('messages that help the student are shown, reworded', () {
      expect(UserMessages.forApiError(409, 'This listing is no longer available'), 'This listing is no longer available.');
      expect(UserMessages.forApiError(400, 'You cannot order your own listing'), "You can't order your own listing.");
      expect(UserMessages.forApiError(409, 'This user already rated this exchange'), 'You already rated this exchange.');
      expect(UserMessages.forApiError(409, 'This exchange is already completed'), 'This exchange was already completed.');
      expect(UserMessages.forApiError(400, 'The meeting has to be in the future'), 'Pick a meeting time in the future.');
      expect(UserMessages.forApiError(400, 'Overlaps with Calculus II on the same day'),
          'Overlaps with Calculus II on the same day.');
    });

    test('a validator line about a field the student typed keeps its specific hint', () {
      expect(UserMessages.forApiError(400, 'password must be longer than or equal to 8 characters'),
          'Your password is too short (at least 8 characters).');
    });
  });

  group('guardRequest', () {
    Future<DataException> failure(ApiException error) async {
      try {
        await guardRequest<void>(() async => throw error);
      } on DataException catch (e) {
        return e;
      }
      fail('guardRequest did not throw');
    }

    test('a 404 for a wrong URL is the generic message, not "Cannot GET …"', () async {
      final e = await failure(const ApiException(404, 'Cannot GET /ratings/user/abc'));
      expect(e.message, UserMessages.generic);
      expect(e.message, isNot(contains('/ratings')));
    });

    test('a known conflict keeps its friendly text', () async {
      final e = await failure(const ApiException(409, 'This listing is already sold'));
      expect(e.message, 'This listing was already sold.');
    });

    test('5xx is still a NoConnectionException, so offline fallbacks keep working', () async {
      expect(await failure(const ApiException(503, 'Service Unavailable')), isA<NoConnectionException>());
    });
  });

  test('the fingerprint prompt is in English and names the app', () {
    expect(BiometricAuthService.reason, "Confirm it's you to open Campus Swap");
  });

  test('the Seller Profile asks the back-end route that exists: GET /ratings?userId=', () async {
    const sellerId = 'ae974ace-7898-4727-97c1-432e6977ba2e';
    late Uri asked;
    final remote = MarketplaceRemoteDataSourceImpl(
      apiClient: ApiClient(
        baseUrl: 'https://api.test/',
        client: MockClient((request) async {
          asked = request.url;
          return http.Response(
            jsonEncode([
              {
                'id': '11111111-1111-4111-8111-111111111111',
                'exchangeId': '22222222-2222-4222-8222-222222222222',
                'raterId': '33333333-3333-4333-8333-333333333333',
                'ratedId': sellerId,
                'stars': 5,
                'tags': ['On time'],
                'review': 'Great',
                'createdAt': '2026-11-30T15:00:00.000Z',
                'rater': {'id': '33333333-3333-4333-8333-333333333333', 'fullName': 'Ana', 'major': 'Systems', 'faculty': null, 'rating': '4.5'},
              },
            ]),
            200,
          );
        }),
      ),
    );

    final ratings = await remote.getRatingsForUser(sellerId);

    expect(asked.path, '/ratings');
    expect(asked.queryParameters, {'userId': sellerId});
    expect(ratings.single.stars, 5);
    expect(ratings.single.rater?.fullName, 'Ana');
  });
}
