import '../consumer_profile_entity.dart';

// Persistence can isolate IDs for wallet aliases that are not globally unique.
abstract interface class ScopedConsumerIds {
  String consumerIdFor(String walletId, String key);
}

String scopedConsumerId(
  ConsumerProfileRepository repository,
  String walletId,
  String key,
) => repository is ScopedConsumerIds
    ? (repository as ScopedConsumerIds).consumerIdFor(walletId, key)
    : '${walletId}_$key';

abstract class ConsumerProfileRepository {
  Future<List<ConsumerProfileEntity>> getAll();

  Future<List<ConsumerProfileEntity>> getByWalletId(
    String walletId,
  );

  Future<ConsumerProfileEntity?> getById(
    String id,
  );

  Future<void> save(
    ConsumerProfileEntity consumer,
  );

  Future<void> delete(
    String id,
  );
}
