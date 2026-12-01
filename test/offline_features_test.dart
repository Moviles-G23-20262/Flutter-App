import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_front_end/app/network/api_client.dart';
import 'package:flutter_front_end/model/data_sources/auth_remote_data_source.dart';
import 'package:flutter_front_end/model/data_sources/local/app_database.dart';
import 'package:flutter_front_end/model/data_sources/local/draft_store.dart';
import 'package:flutter_front_end/model/data_sources/local/outbox_store.dart';
import 'package:flutter_front_end/model/data_sources/local/response_cache.dart';
import 'package:flutter_front_end/model/data_sources/marketplace_remote_data_source.dart';
import 'package:flutter_front_end/model/data_sources/meetup_remote_data_source.dart';
import 'package:flutter_front_end/model/data_sources/remote_outbox_sender.dart';
import 'package:flutter_front_end/model/data_sources/session_storage.dart';
import 'package:flutter_front_end/model/dto/auth_session_model.dart';
import 'package:flutter_front_end/model/entities/exchange_entity.dart';
import 'package:flutter_front_end/model/entities/material_entity.dart';
import 'package:flutter_front_end/model/entities/pending_items.dart';
import 'package:flutter_front_end/model/entities/registration_data.dart';
import 'package:flutter_front_end/model/entities/user_entity.dart';
import 'package:flutter_front_end/model/entities/user_summary.dart';
import 'package:flutter_front_end/model/exceptions/data_exceptions.dart';
import 'package:flutter_front_end/model/repositories/connectivity_repository.dart';
import 'package:flutter_front_end/model/repositories/impl/auth_repository_impl.dart';
import 'package:flutter_front_end/model/repositories/impl/draft_repositories_impl.dart';
import 'package:flutter_front_end/model/repositories/impl/marketplace_repositories_impl.dart';
import 'package:flutter_front_end/model/repositories/impl/pending_action_repository_impl.dart';
import 'package:flutter_front_end/model/repositories/marketplace_repositories.dart';
import 'package:flutter_front_end/model/services/outbox_sync_service.dart';
import 'package:flutter_front_end/model/services/session_owner.dart';
import 'package:flutter_front_end/model/use_cases/marketplace_use_cases.dart';
import 'package:flutter_front_end/model/use_cases/pending_action_use_cases.dart';
import 'package:flutter_front_end/model/use_cases/rating_draft_use_cases.dart';
import 'package:flutter_front_end/view_model/complete_exchange_view_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _ana = UserEntity(
  id: 'ana-id',
  email: 'ana@uniandes.edu.co',
  fullName: 'Ana Gomez',
  major: 'ISIS',
  rating: 4.5,
  createdAt: DateTime.utc(2026, 8, 1),
);

AppDatabase _memoryDatabase() => AppDatabase.withFactory(databaseFactoryFfi);

// ─── Auth fakes ───────────────────────────────────────────────────────────────

class _FakeAuthRemote implements AuthRemoteDataSource {
  Exception? meError;
  Future<UserEntity>? meResponse;
  UserEntity me_ = _ana;

  @override
  Future<AuthSessionModel> login({required String email, required String password}) async =>
      AuthSessionModel(user: me_, accessToken: 'jwt-ana');

  @override
  Future<AuthSessionModel> register(RegistrationData data) => throw UnimplementedError();

  @override
  Future<UserEntity> me() async {
    if (meError != null) throw meError!;
    final response = meResponse;
    if (response != null) return response;
    return me_;
  }

  @override
  Future<UserEntity> updateProfile({
    required String userId,
    required String fullName,
    required String major,
    String? faculty,
  }) =>
      throw UnimplementedError();
}

class _MemorySession implements SessionStorage {
  String? token;

  @override
  Future<String?> readToken() async => token;

  @override
  Future<void> saveToken(String token) async => this.token = token;

  @override
  Future<void> clear() async => token = null;
}

class _MemoryBiometric implements BiometricCredentialStorage {
  String? token;
  String? email;

  @override
  Future<String?> readToken() async => token;

  @override
  Future<String?> readEmail() async => email;

  @override
  Future<void> save({required String token, required String email}) async {
    this.token = token;
    this.email = email;
  }

  @override
  Future<void> clear() async => token = email = null;
}

// ─── Exchange fakes ───────────────────────────────────────────────────────────

const _seller = UserSummary(id: 'luis-id', fullName: 'Luis Perez', major: 'ISIS', rating: 4);

ExchangeEntity _exchange({
  ExchangeStatusEnum status = ExchangeStatusEnum.PENDING,
  DateTime? buyerConfirmedAt,
}) => ExchangeEntity(
      id: 'ex-1',
      orderNumber: 1001,
      materialId: 'm-1',
      buyerId: _ana.id,
      sellerId: _seller.id,
      price: 20000,
      status: status,
      buyerConfirmedAt: buyerConfirmedAt,
      seller: _seller,
    );

class _FakeExchanges implements ExchangeRepository {
  Object? completeError;
  Object? rateError;
  ExchangeEntity? confirmation;
  final List<NewRating> ratings = [];

  @override
  Future<ExchangeEntity> complete(String exchangeId, {MaterialConditionEnum? receivedCondition}) async {
    if (completeError != null) throw completeError!;
    return confirmation ?? _exchange(status: ExchangeStatusEnum.COMPLETED);
  }

  @override
  Future<void> rate(NewRating rating) async {
    if (rateError != null) throw rateError!;
    ratings.add(rating);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

class _OfflineNetwork implements ConnectivityRepository {
  @override
  Future<bool> isOnline() async => false;

  @override
  Stream<bool> watch() => const Stream.empty();
}

class _RecordingSender implements OutboxSender {
  final List<String> sent = [];
  final Map<PendingActionKind, Object> refuse = {};

  @override
  Future<void> sendAction(PendingAction action) async {
    final error = refuse[action.kind];
    if (error != null) throw error;
    sent.add('${action.kind.name}:${action.groupId}');
  }

  @override
  Future<String> uploadPhoto(String path) async => 'https://cdn.test/photo.jpg';

  @override
  Future<void> createListing(Map<String, dynamic> body) async => sent.add('listing');

  @override
  Future<void> sendMessage(PendingMessage message) async => sent.add('message');
}

// ─── Wishlist fake ────────────────────────────────────────────────────────────

class _FakeMarketRemote implements MarketplaceRemoteDataSource {
  Exception? error;
  List<Object?> wishlist = [];

  @override
  Future<Object?> getWishlistJson() async {
    if (error != null) throw error!;
    return wishlist;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

Map<String, Object?> _wishlistJson(String id) => {
      'id': id,
      'userId': _ana.id,
      'materialId': 'm-$id',
      'createdAt': '2026-10-20T10:00:00.000Z',
    };

void main() {
  sqfliteFfiInit();

  // ─── B · Offline session start ─────────────────────────────────────────────

  group('Offline session start', () {
    late AppDatabase db;
    late _FakeAuthRemote remote;
    late _MemorySession session;
    late _MemoryBiometric biometric;
    late ApiClient apiClient;
    late SessionOwner owner;

    AuthRepositoryImpl newRepository() => AuthRepositoryImpl(
          remote: remote,
          storage: session,
          biometricStorage: biometric,
          apiClient: apiClient,
          profileCache: ResponseCache(db),
          sessionOwner: owner,
        );

    setUp(() {
      db = _memoryDatabase();
      remote = _FakeAuthRemote();
      session = _MemorySession();
      biometric = _MemoryBiometric();
      apiClient = ApiClient(baseUrl: 'https://api.test', client: MockClient((_) async => http.Response('', 200)));
      owner = SessionOwner();
    });
    tearDown(() => db.close());

    test('after a sign-in, an offline launch opens with the saved profile and keeps the token', () async {
      await newRepository().login(email: _ana.email, password: 'pw');

      // Next launch, no network.
      remote.meError = const NetworkException('offline');
      apiClient.authToken = null;
      final user = await newRepository().restoreSession();

      expect(user?.id, _ana.id);
      expect(user?.fullName, 'Ana Gomez');
      expect(apiClient.authToken, 'jwt-ana', reason: 'requests work as soon as the connection is back');
      expect(owner.userId, _ana.id);
    });

    test('once the server answers, the session is verified and the profile refreshed', () async {
      await newRepository().login(email: _ana.email, password: 'pw');
      remote.meError = const NetworkException('offline');
      final repository = newRepository();
      await repository.restoreSession();

      expect(await repository.verifySession(), isNull, reason: 'still offline');

      remote.meError = null;
      remote.me_ = UserEntity(
        id: _ana.id,
        email: _ana.email,
        fullName: 'Ana María Gomez',
        major: 'ISIS',
        rating: 4.8,
        createdAt: _ana.createdAt,
      );
      expect((await repository.verifySession())?.fullName, 'Ana María Gomez');
      expect(await repository.verifySession(), isNull, reason: 'nothing left to verify');
    });

    test('a 503 at launch opens the saved profile and preserves the session', () async {
      await newRepository().login(email: _ana.email, password: 'pw');
      remote.meError = const ApiException(503, 'temporarily unavailable');
      apiClient.authToken = null;

      expect((await newRepository().restoreSession())?.id, _ana.id);
      expect(apiClient.authToken, 'jwt-ana');
      expect(owner.userId, _ana.id);
    });

    test('a slow session check cannot put a signed-out owner back in the cache', () async {
      final repository = newRepository();
      await repository.login(email: _ana.email, password: 'pw');
      remote.meError = const NetworkException('offline');
      await repository.restoreSession();
      remote.meError = null;
      final response = Completer<UserEntity>();
      remote.meResponse = response.future;
      final verification = repository.verifySession();

      await repository.forgetBiometrics();
      await repository.logout();
      response.complete(_ana);

      expect(await verification, isNull);
      expect(owner.userId, isNull);
      session.token = 'jwt-ana';
      remote.meError = const NetworkException('offline');
      expect(await repository.restoreSession(), isNull);
    });

    test('a token the server rejects on reconnect ends the session and drops the saved profile', () async {
      await newRepository().login(email: _ana.email, password: 'pw');
      remote.meError = const NetworkException('offline');
      final repository = newRepository();
      await repository.restoreSession();

      remote.meError = const ApiException(401, 'expired');
      expect(await repository.verifySession(), isNull);
      expect(session.token, isNull);

      remote.meError = const NetworkException('offline');
      expect(await newRepository().restoreSession(), isNull, reason: 'no profile left to open offline');
    });

    test('without a saved profile an offline launch still shows the login screen', () async {
      session.token = 'jwt-ana';
      remote.meError = const NetworkException('offline');

      expect(await newRepository().restoreSession(), isNull);
      expect(apiClient.authToken, isNull);
      expect(session.token, 'jwt-ana', reason: 'kept for the next launch');
    });

    test('signing out forgets the profile, unless it is the fingerprint account', () async {
      final repository = newRepository();
      await repository.login(email: _ana.email, password: 'pw'); // also enrolls the fingerprint
      await repository.forgetBiometrics();
      await repository.logout();

      session.token = 'jwt-ana';
      remote.meError = const NetworkException('offline');
      expect(await newRepository().restoreSession(), isNull);
      expect(owner.userId, isNull);
    });

    test('Quick Unlock works offline for the fingerprint account', () async {
      final repository = newRepository();
      await repository.login(email: _ana.email, password: 'pw');
      await repository.logout();

      remote.meError = const NetworkException('offline');
      final user = await newRepository().restoreWithBiometricCredential();

      expect(user?.id, _ana.id);
      expect(session.token, 'jwt-ana');
    });
  });

  // ─── A + E · Rating draft and offline exchange steps ───────────────────────

  group('Complete exchange: draft and offline steps', () {
    late AppDatabase db;
    late OutboxStore outbox;
    late _FakeExchanges exchanges;
    late RatingDraftRepositoryImpl drafts;
    late List<ExchangeEntity> updated;

    CompleteExchangeViewModel newViewModel({bool completionQueued = false}) {
      final pending = PendingActionRepositoryImpl(outbox);
      return CompleteExchangeViewModel(
        exchange: _exchange(),
        userId: _ana.id,
        completeExchange: CompleteExchangeUseCase(exchanges),
        rateUser: RateUserUseCase(exchanges),
        queueCompletion: QueueExchangeCompletionUseCase(pending),
        queueRating: QueueRatingUseCase(pending),
        loadDraft: LoadRatingDraftUseCase(drafts),
        saveDraft: SaveRatingDraftUseCase(drafts),
        clearDraft: ClearRatingDraftUseCase(drafts),
        onExchangeUpdated: updated.add,
        completionQueued: completionQueued,
      );
    }

    void fillForm(CompleteExchangeViewModel vm) {
      for (var i = 0; i < CompleteExchangeViewModel.checklist.length; i++) {
        vm.toggleCheck(i);
      }
      vm
        ..setReceivedCondition(MaterialConditionEnum.GOOD)
        ..setStars(4)
        ..toggleTag('Punctual')
        ..setReview('Great book');
    }

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      db = _memoryDatabase();
      outbox = OutboxStore(db);
      exchanges = _FakeExchanges();
      drafts = RatingDraftRepositoryImpl(DraftStore());
      updated = [];
    });
    tearDown(() => db.close());

    test('the form is saved 0.4 s after the last change and comes back when the screen reopens', () async {
      final first = newViewModel();
      fillForm(first);
      await Future<void>.delayed(CompleteExchangeViewModel.draftDelay + const Duration(milliseconds: 100));
      first.dispose();

      final reopened = newViewModel();
      await reopened.init();

      expect(reopened.restoredDraft, isTrue);
      expect(reopened.allChecked, isTrue);
      expect(reopened.receivedCondition, MaterialConditionEnum.GOOD);
      expect(reopened.stars, 4);
      expect(reopened.selectedTags, {'Punctual'});
      expect(reopened.review, 'Great book');
    });

    test('leaving before the 0.4 s still saves the last change', () async {
      final first = newViewModel();
      first.setStars(5);
      first.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final reopened = newViewModel();
      await reopened.init();
      expect(reopened.stars, 5);
    });

    test('online, it completes, rates and deletes the draft', () async {
      final vm = newViewModel();
      fillForm(vm);

      expect(await vm.submit(), ExchangeSubmitOutcome.sent);

      expect(updated.single.isCompleted, isTrue);
      expect(exchanges.ratings.single.review, 'Great book');
      expect(await drafts.load(userId: _ana.id, exchangeId: 'ex-1'), isNull);
      expect(await outbox.actions(_ana.id), isEmpty);
    });

    test('offline, the completion and the rating are queued in order and the draft is deleted', () async {
      exchanges.completeError = const NoConnectionException();
      final vm = newViewModel();
      fillForm(vm);

      expect(await vm.submit(), ExchangeSubmitOutcome.savedOffline);

      final queued = await outbox.actions(_ana.id);
      expect(queued.map((a) => a.kind), [PendingActionKind.completeExchange, PendingActionKind.rate]);
      expect(queued.every((a) => a.groupId == 'ex-1'), isTrue);
      expect(queued.first.payload['receivedCondition'], 'GOOD');
      expect(queued.last.payload['stars'], 4);
      expect(vm.ratingQueued, isTrue);
      expect(vm.canSubmit, isFalse);
      expect(await drafts.load(userId: _ana.id, exchangeId: 'ex-1'), isNull);
    });

    test('a saved confirmation queues the rating while the other party has not confirmed', () async {
      exchanges.confirmation = _exchange(buyerConfirmedAt: DateTime(2026, 11, 27));
      final vm = newViewModel();
      fillForm(vm);

      expect(await vm.submit(), ExchangeSubmitOutcome.waitingForOtherParty);
      expect(updated.single.isPending, isTrue);
      expect(exchanges.ratings, isEmpty);
      expect((await outbox.actions(_ana.id)).single.kind, PendingActionKind.rate);
    });

    test('completed online but the rating had no connection: only the rating is queued', () async {
      exchanges.rateError = const NoConnectionException();
      final vm = newViewModel();
      fillForm(vm);

      expect(await vm.submit(), ExchangeSubmitOutcome.savedOffline);

      expect(updated.single.isCompleted, isTrue);
      expect((await outbox.actions(_ana.id)).single.kind, PendingActionKind.rate);
    });

    test('a refusal keeps the form and the draft', () async {
      exchanges.rateError = const DataException('You already rated this exchange.');
      final vm = newViewModel(completionQueued: true);
      fillForm(vm);
      await Future<void>.delayed(CompleteExchangeViewModel.draftDelay + const Duration(milliseconds: 100));

      expect(await vm.submit(), ExchangeSubmitOutcome.failed);
      expect(vm.errorMessage, 'You already rated this exchange.');
      expect(vm.stars, 4);
      expect(await drafts.load(userId: _ana.id, exchangeId: 'ex-1'), isNotNull);
    });
  });

  group('Sending queued exchange steps', () {
    late AppDatabase db;
    late OutboxStore outbox;
    late PendingActionRepositoryImpl pending;
    late _RecordingSender sender;
    late OutboxSyncService sync;
    final now = DateTime(2026, 10, 26, 12);

    setUp(() {
      db = _memoryDatabase();
      outbox = OutboxStore(db);
      pending = PendingActionRepositoryImpl(outbox);
      sender = _RecordingSender();
      sync = OutboxSyncService(store: outbox, sender: sender, connectivity: _OfflineNetwork(), now: () => now);
    });
    tearDown(() async {
      sync.dispose();
      await db.close();
    });

    const rating = NewRating(exchangeId: 'ex-1', ratedId: 'luis-id', stars: 5);

    test('a rating is sent after the completion of the same exchange', () async {
      await pending.queueCompletion(ownerId: 'ana', exchangeId: 'ex-1');
      await pending.queueRating(ownerId: 'ana', rating: rating);

      sync.start('ana');
      await sync.flush();

      expect(sender.sent, ['completeExchange:ex-1', 'rate:ex-1']);
      expect(await outbox.actions('ana'), isEmpty);
    });

    test('a refused completion holds the rating back, with the reason kept', () async {
      sender.refuse[PendingActionKind.completeExchange] = const ApiException(409, 'This exchange is already cancelled');
      await pending.queueCompletion(ownerId: 'ana', exchangeId: 'ex-1');
      await pending.queueRating(ownerId: 'ana', rating: rating);

      sync.start('ana');
      await sync.flush();

      expect(sender.sent, isEmpty);
      final left = await outbox.actions('ana');
      expect(left.first.status, PendingStatus.refused);
      expect(left.first.lastError, 'This exchange was already cancelled.');
      expect(left.last.status, PendingStatus.waiting);
    });

    test('a rating waiting for the other party never blocks another exchange', () async {
      sender.refuse[PendingActionKind.rate] = const OutboxActionDeferred();
      await pending.queueRating(ownerId: 'ana', rating: rating);
      await pending.queueCompletion(ownerId: 'ana', exchangeId: 'ex-2');

      sync.start('ana');
      await sync.flush();

      expect(sender.sent, ['completeExchange:ex-2']);
      final waiting = (await outbox.actions('ana')).single;
      expect(waiting.status, PendingStatus.waiting);
      expect(waiting.attempts, 0);

      sender.refuse.clear();
      await sync.flush();
      expect(sender.sent.last, 'rate:ex-1');
      expect(await outbox.actions('ana'), isEmpty);
    });

    test('an expired meeting proposal is refused without blocking a new proposal in the same chat', () async {
      await pending.queueMeetingProposal(
        ownerId: 'ana',
        chatRoomId: 'r1',
        meetingPointId: 'zone-1',
        startsAt: now.subtract(const Duration(hours: 1)),
        endsAt: now,
      );
      await pending.queueMeetingProposal(
        ownerId: 'ana',
        chatRoomId: 'r1',
        meetingPointId: 'zone-1',
        startsAt: now.add(const Duration(days: 1)),
        endsAt: now.add(const Duration(days: 1, hours: 1)),
      );

      sync.start('ana');
      await sync.flush();

      expect(sender.sent, ['proposeMeeting:r1']);
      final late = (await outbox.actions('ana')).single;
      expect(late.status, PendingStatus.refused);
      expect(late.lastError, contains('already passed'));
    });

    test('screens are told when a step is queued and when it leaves the outbox', () async {
      final updates = <int>[];
      final subscription = pending.watch('ana').listen((actions) => updates.add(actions.length));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      await pending.queueRating(ownerId: 'ana', rating: rating);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      sync.start('ana');
      await sync.flush();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(updates.first, 0);
      expect(updates, contains(1));
      expect(updates.last, 0);
      await subscription.cancel();
    });
  });

  group('Meeting proposal delivery over HTTP', () {
    late AppDatabase db;
    late OutboxStore outbox;
    late PendingActionRepositoryImpl pending;
    late OutboxSyncService sync;
    late DateTime now;
    late List<String> requests;
    late List<String> postedIds;
    Map<String, dynamic>? received;

    setUp(() {
      db = _memoryDatabase();
      outbox = OutboxStore(db);
      pending = PendingActionRepositoryImpl(outbox);
      now = DateTime.utc(2026, 11, 27, 12);
      requests = [];
      postedIds = [];
      received = null;
      final api = ApiClient(
        baseUrl: 'https://api.test',
        client: MockClient((request) async {
          requests.add(request.method);
          if (request.method == 'GET') {
            expect(request.url.queryParameters['chatRoomId'], 'r1');
            return http.Response(jsonEncode([?received]), 200);
          }
          final payload = jsonDecode(request.body) as Map<String, dynamic>;
          final id = payload['clientId'] as String;
          postedIds.add(id);
          expect((await outbox.actions('ana')).single.id, id);
          received ??= {...payload, 'id': id, 'proposerId': 'ana', 'status': 'PENDING'};
          if (postedIds.length == 1) throw http.ClientException('The response was lost');
          return http.Response(jsonEncode(received), 201);
        }),
      );
      sync = OutboxSyncService(
        store: outbox,
        sender: RemoteOutboxSender(_FakeMarketRemote(), MeetupRemoteDataSourceImpl(apiClient: api)),
        connectivity: _OfflineNetwork(),
        now: () => now,
      );
    });

    tearDown(() async {
      sync.dispose();
      await db.close();
    });

    Future<PendingAction> queueProposal(DateTime startsAt) => pending.queueMeetingProposal(
          ownerId: 'ana',
          chatRoomId: 'r1',
          meetingPointId: 'zone-1',
          startsAt: startsAt,
          endsAt: startsAt.add(const Duration(hours: 1)),
        );

    test('a retry reuses the ID that was saved before the first request', () async {
      final action = await queueProposal(now.add(const Duration(hours: 1)));
      sync.start('ana');
      await sync.flush();
      expect((await outbox.actions('ana')).single.status, PendingStatus.waiting);

      await sync.flush();

      expect(postedIds, [action.id, action.id]);
      expect(await outbox.actions('ana'), isEmpty);
    });

    test('after expiry, a read confirms a proposal whose first response was lost', () async {
      await queueProposal(now.add(const Duration(hours: 1)));
      sync.start('ana');
      await sync.flush();
      now = now.add(const Duration(hours: 2));

      await sync.flush();

      expect(requests, ['POST', 'GET']);
      expect(await outbox.actions('ana'), isEmpty);
    });

    test('a proposal the server never received is refused without posting it after expiry', () async {
      await queueProposal(now.subtract(const Duration(hours: 2)));
      sync.start('ana');
      await sync.flush();

      expect(requests, ['GET']);
      final expired = (await outbox.actions('ana')).single;
      expect(expired.status, PendingStatus.refused);
      expect(expired.lastError, contains('already passed'));
    });
  });

  test('upgrading the database from version 1 keeps queued messages and adds pending_actions', () async {
    final dir = await Directory.systemTemp.createTemp('campus_swap_db');
    final path = '${dir.path}/upgrade.db';
    final v1 = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) async {
          await db.execute('CREATE TABLE cached_responses (owner_id TEXT NOT NULL, cache_key TEXT NOT NULL, '
              'body TEXT NOT NULL, saved_at INTEGER NOT NULL, PRIMARY KEY (owner_id, cache_key))');
          await db.execute('CREATE TABLE pending_messages (id TEXT PRIMARY KEY, owner_id TEXT NOT NULL, '
              'chat_room_id TEXT NOT NULL, content TEXT NOT NULL, created_at INTEGER NOT NULL, '
              'status TEXT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, last_error TEXT)');
          await db.execute('CREATE TABLE pending_listings (id TEXT PRIMARY KEY, owner_id TEXT NOT NULL, '
              'payload TEXT NOT NULL, photo_paths TEXT NOT NULL, created_at INTEGER NOT NULL, '
              'status TEXT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, last_error TEXT)');
          await db.insert('pending_messages', {
            'id': 'm1',
            'owner_id': 'ana',
            'chat_room_id': 'r1',
            'content': 'written before the update',
            'created_at': 1,
            'status': 'waiting',
          });
        },
      ),
    );
    await v1.close();

    final upgraded = AppDatabase.withFactory(databaseFactoryFfi, path: path);
    final store = OutboxStore(upgraded);

    expect((await store.messages('ana')).single.content, 'written before the update');
    await store.enqueueAction(ownerId: 'ana', kind: PendingActionKind.rate, groupId: 'ex-1', payload: {});
    expect(await store.actions('ana'), hasLength(1));
    expect(await (await upgraded.database).getVersion(), AppDatabase.version);

    await upgraded.close();
    await dir.delete(recursive: true);
  });

  // ─── F · Offline wishlist ──────────────────────────────────────────────────

  group('Offline wishlist', () {
    late AppDatabase db;
    late _FakeMarketRemote remote;
    late SessionOwner owner;
    late WishlistRepositoryImpl repository;

    setUp(() {
      db = _memoryDatabase();
      remote = _FakeMarketRemote();
      owner = SessionOwner()..signedIn(_ana.id);
      repository = WishlistRepositoryImpl(remote, cache: ResponseCache(db), owner: owner);
    });
    tearDown(() => db.close());

    test('online it is fresh; offline it is the saved copy with its age', () async {
      remote.wishlist = [_wishlistJson('w1'), _wishlistJson('w2')];
      final fresh = await repository.getWishlist();
      expect(fresh.isSavedCopy, isFalse);
      expect(fresh.items.map((w) => w.id), ['w1', 'w2']);

      remote.error = const NetworkException('offline');
      final saved = await WishlistRepositoryImpl(remote, cache: ResponseCache(db), owner: owner).getWishlist();

      expect(saved.isSavedCopy, isTrue);
      expect(saved.items.map((w) => w.id), ['w1', 'w2']);
    });

    test("another account on the same phone never sees it", () async {
      remote.wishlist = [_wishlistJson('w1')];
      await repository.getWishlist();

      owner.signedIn('luis-id');
      remote.error = const NetworkException('offline');

      expect(repository.getWishlist(), throwsA(isA<NoConnectionException>()));
    });

    test('a sold or removed favorite disappears from the copy on the next load', () async {
      remote.wishlist = [_wishlistJson('w1'), _wishlistJson('w2')];
      await repository.getWishlist();
      remote.wishlist = [_wishlistJson('w2')];
      await repository.getWishlist();

      remote.error = const NetworkException('offline');
      expect((await repository.getWishlist()).items.map((w) => w.id), ['w2']);
    });
  });
}
