import '../exceptions/data_exceptions.dart';
import 'api_validation_messages.dart';

/// The only place that decides what an error looks like to the student.
///
/// The server's own text is written for developers ("Material 3f2a… not found",
/// "chatRoomId is required", "Cannot GET /ratings/user/…") and must never reach the screen as
/// is. A server message is shown only when it is in [_friendly], already reworded for students;
/// anything else gets a short message that depends only on the kind of error.
abstract final class UserMessages {
  /// Anything we cannot explain better, including our own bugs (a wrong URL answers 404).
  static const String generic = 'Something went wrong. Please try again later.';

  static const String invalidData = ApiValidationMessages.generic;
  static const String notAllowed = "You can't do this.";
  static const String photoTooLarge = 'This photo is too large. Try a smaller one.';
  static const String sessionExpired = 'Your session expired. Please log in again.';

  /// Something saved on the phone was not sent yet: no connection.
  static const String waitingForConnection = 'Waiting for a connection. It will be sent automatically.';

  /// Something saved on the phone was not sent yet: the server did not answer properly.
  static const String waitingForServer = 'Campus Swap is not responding. It will be sent automatically.';

  /// Something saved on the phone failed for a reason we did not expect; it is tried again.
  static const String retryingSoon = 'Something went wrong. Trying again soon.';

  /// A queued listing photo was deleted from the phone.
  static const String photoMissing = 'A photo of this listing is no longer on the phone.';

  /// Server messages worth showing, with the wording the student sees.
  static const Map<String, String> _friendly = {
    // Orders and exchanges.
    'This listing is no longer available': 'This listing is no longer available.',
    'This listing is already sold': 'This listing was already sold.',
    'This listing is no longer reserved for this exchange': 'This listing is no longer reserved for this order.',
    'You cannot order your own listing': "You can't order your own listing.",
    'This exchange was already closed': 'This exchange was already closed.',
    'This exchange is already completed': 'This exchange was already completed.',
    'This exchange is already cancelled': 'This exchange was already cancelled.',
    'Only the buyer says in what condition the item arrived': 'Only the buyer can say in what condition the item arrived.',
    'Only the buyer or the seller can confirm the exchange': 'Only the buyer or the seller can confirm this exchange.',
    'You are not part of this exchange': "You're not part of this exchange.",
    'An exchange without a price cannot be completed': "This exchange has no price, so it can't be completed.",
    // Listings.
    'This listing is reserved or sold, or has a pending order, so it cannot be edited':
        "This listing can't be edited while it's reserved, sold or has a pending order.",
    'Only the seller can change this listing': 'Only the seller can change this listing.',
    'Only JPEG, PNG or WebP images are accepted': 'Only JPEG, PNG or WebP photos are accepted.',
    // Chat and meetups.
    'You are not part of this conversation': "You're not part of this conversation.",
    'This message could not be sent. Please write a new one.': 'This message could not be sent. Please write a new one.',
    'A meeting can last at most 4 hours': 'A meeting can last at most 4 hours.',
    'The meeting has to be in the future': 'Pick a meeting time in the future.',
    'The meeting has to end after it starts': 'The meeting has to end after it starts.',
    'This meeting point is no longer available': 'This meeting point is no longer available. Pick another one.',
    'This meeting time has already passed': 'This meeting time has already passed. Pick another one.',
    'This proposal could not be sent. Please create a new one.': 'This proposal could not be sent. Please create a new one.',
    'This proposal was already answered': 'This proposal was already answered.',
    // Raised by the app itself (OutboxSyncService) for a queued proposal whose time went by.
    'That time already passed. Propose another one.': 'That time already passed. Propose another one.',
    'Only who proposed the meeting can withdraw it': 'Only the person who proposed the meeting can withdraw it.',
    'The other person has to answer your proposal': 'The other person has to answer your proposal.',
    // Ratings.
    'A user cannot rate themselves': "You can't rate yourself.",
    'Only the buyer and the seller of this exchange can rate each other':
        'Only the buyer and the seller of this exchange can rate each other.',
    'You can rate each other once the exchange is completed': 'You can rate each other once the exchange is completed.',
    'This user already rated this exchange': 'You already rated this exchange.',
    // Schedule and account.
    'A class has to end after it starts': 'A class has to end after it starts.',
    'A user with this email already exists': 'An account with this email already exists.',
  };

  /// "Overlaps with Calculus on the same day": the label is the student's own class name.
  static final RegExp _overlap = RegExp(r'^Overlaps with (.{1,80}) on the same day$');

  /// What to show for a request the server answered with [statusCode] and [serverMessage].
  static String forApiError(int statusCode, String serverMessage) {
    final text = serverMessage.trim();
    final known = _friendly[text];
    if (known != null) return known;
    final overlap = _overlap.firstMatch(text);
    if (overlap != null) return 'Overlaps with ${overlap.group(1)} on the same day.';

    if (statusCode == 408 || statusCode == 429 || statusCode >= 500) return temporarilyUnavailableMessage;
    switch (statusCode) {
      case 400:
        // Validator lines ("password must be…") about fields the student filled in; anything else
        // reads as the generic "not valid" text.
        return ApiValidationMessages.friendly(text);
      case 401:
        return sessionExpired;
      case 403:
        return notAllowed;
      case 413:
        return photoTooLarge;
      default:
        return generic;
    }
  }
}
