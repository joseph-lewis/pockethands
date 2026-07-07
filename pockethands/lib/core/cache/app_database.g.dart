// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_database.dart';

// ignore_for_file: type=lint
class $CacheMetaTable extends CacheMeta
    with TableInfo<$CacheMetaTable, CacheMetaData> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $CacheMetaTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _keyMeta = const VerificationMeta('key');
  @override
  late final GeneratedColumn<String> key = GeneratedColumn<String>(
      'key', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _valueMeta = const VerificationMeta('value');
  @override
  late final GeneratedColumn<String> value = GeneratedColumn<String>(
      'value', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _updatedAtMeta =
      const VerificationMeta('updatedAt');
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
      'updated_at', aliasedName, true,
      type: DriftSqlType.dateTime, requiredDuringInsert: false);
  @override
  List<GeneratedColumn> get $columns => [key, value, updatedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'cache_meta';
  @override
  VerificationContext validateIntegrity(Insertable<CacheMetaData> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('key')) {
      context.handle(
          _keyMeta, key.isAcceptableOrUnknown(data['key']!, _keyMeta));
    } else if (isInserting) {
      context.missing(_keyMeta);
    }
    if (data.containsKey('value')) {
      context.handle(
          _valueMeta, value.isAcceptableOrUnknown(data['value']!, _valueMeta));
    } else if (isInserting) {
      context.missing(_valueMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(_updatedAtMeta,
          updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {key};
  @override
  CacheMetaData map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return CacheMetaData(
      key: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}key'])!,
      value: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}value'])!,
      updatedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}updated_at']),
    );
  }

  @override
  $CacheMetaTable createAlias(String alias) {
    return $CacheMetaTable(attachedDatabase, alias);
  }
}

class CacheMetaData extends DataClass implements Insertable<CacheMetaData> {
  final String key;
  final String value;
  final DateTime? updatedAt;
  const CacheMetaData({required this.key, required this.value, this.updatedAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['key'] = Variable<String>(key);
    map['value'] = Variable<String>(value);
    if (!nullToAbsent || updatedAt != null) {
      map['updated_at'] = Variable<DateTime>(updatedAt);
    }
    return map;
  }

  CacheMetaCompanion toCompanion(bool nullToAbsent) {
    return CacheMetaCompanion(
      key: Value(key),
      value: Value(value),
      updatedAt: updatedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(updatedAt),
    );
  }

  factory CacheMetaData.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return CacheMetaData(
      key: serializer.fromJson<String>(json['key']),
      value: serializer.fromJson<String>(json['value']),
      updatedAt: serializer.fromJson<DateTime?>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'key': serializer.toJson<String>(key),
      'value': serializer.toJson<String>(value),
      'updatedAt': serializer.toJson<DateTime?>(updatedAt),
    };
  }

  CacheMetaData copyWith(
          {String? key,
          String? value,
          Value<DateTime?> updatedAt = const Value.absent()}) =>
      CacheMetaData(
        key: key ?? this.key,
        value: value ?? this.value,
        updatedAt: updatedAt.present ? updatedAt.value : this.updatedAt,
      );
  CacheMetaData copyWithCompanion(CacheMetaCompanion data) {
    return CacheMetaData(
      key: data.key.present ? data.key.value : this.key,
      value: data.value.present ? data.value.value : this.value,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('CacheMetaData(')
          ..write('key: $key, ')
          ..write('value: $value, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(key, value, updatedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CacheMetaData &&
          other.key == this.key &&
          other.value == this.value &&
          other.updatedAt == this.updatedAt);
}

class CacheMetaCompanion extends UpdateCompanion<CacheMetaData> {
  final Value<String> key;
  final Value<String> value;
  final Value<DateTime?> updatedAt;
  final Value<int> rowid;
  const CacheMetaCompanion({
    this.key = const Value.absent(),
    this.value = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  CacheMetaCompanion.insert({
    required String key,
    required String value,
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : key = Value(key),
        value = Value(value);
  static Insertable<CacheMetaData> custom({
    Expression<String>? key,
    Expression<String>? value,
    Expression<DateTime>? updatedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (key != null) 'key': key,
      if (value != null) 'value': value,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  CacheMetaCompanion copyWith(
      {Value<String>? key,
      Value<String>? value,
      Value<DateTime?>? updatedAt,
      Value<int>? rowid}) {
    return CacheMetaCompanion(
      key: key ?? this.key,
      value: value ?? this.value,
      updatedAt: updatedAt ?? this.updatedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (key.present) {
      map['key'] = Variable<String>(key.value);
    }
    if (value.present) {
      map['value'] = Variable<String>(value.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('CacheMetaCompanion(')
          ..write('key: $key, ')
          ..write('value: $value, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $CacheConversationsTable extends CacheConversations
    with TableInfo<$CacheConversationsTable, CacheConversation> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $CacheConversationsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
      'id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _selectedRepositoryMeta =
      const VerificationMeta('selectedRepository');
  @override
  late final GeneratedColumn<String> selectedRepository =
      GeneratedColumn<String>('selected_repository', aliasedName, true,
          type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
      'title', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
      'status', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _sandboxIdMeta =
      const VerificationMeta('sandboxId');
  @override
  late final GeneratedColumn<String> sandboxId = GeneratedColumn<String>(
      'sandbox_id', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _lastUpdatedAtMeta =
      const VerificationMeta('lastUpdatedAt');
  @override
  late final GeneratedColumn<DateTime> lastUpdatedAt =
      GeneratedColumn<DateTime>('last_updated_at', aliasedName, true,
          type: DriftSqlType.dateTime, requiredDuringInsert: false);
  static const VerificationMeta _rawJsonMeta =
      const VerificationMeta('rawJson');
  @override
  late final GeneratedColumn<String> rawJson = GeneratedColumn<String>(
      'raw_json', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _cachedAtMeta =
      const VerificationMeta('cachedAt');
  @override
  late final GeneratedColumn<DateTime> cachedAt = GeneratedColumn<DateTime>(
      'cached_at', aliasedName, false,
      type: DriftSqlType.dateTime,
      requiredDuringInsert: false,
      clientDefault: DateTime.now);
  @override
  List<GeneratedColumn> get $columns => [
        accountId,
        id,
        selectedRepository,
        title,
        status,
        sandboxId,
        lastUpdatedAt,
        rawJson,
        cachedAt
      ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'cache_conversations';
  @override
  VerificationContext validateIntegrity(Insertable<CacheConversation> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('selected_repository')) {
      context.handle(
          _selectedRepositoryMeta,
          selectedRepository.isAcceptableOrUnknown(
              data['selected_repository']!, _selectedRepositoryMeta));
    }
    if (data.containsKey('title')) {
      context.handle(
          _titleMeta, title.isAcceptableOrUnknown(data['title']!, _titleMeta));
    }
    if (data.containsKey('status')) {
      context.handle(_statusMeta,
          status.isAcceptableOrUnknown(data['status']!, _statusMeta));
    }
    if (data.containsKey('sandbox_id')) {
      context.handle(_sandboxIdMeta,
          sandboxId.isAcceptableOrUnknown(data['sandbox_id']!, _sandboxIdMeta));
    }
    if (data.containsKey('last_updated_at')) {
      context.handle(
          _lastUpdatedAtMeta,
          lastUpdatedAt.isAcceptableOrUnknown(
              data['last_updated_at']!, _lastUpdatedAtMeta));
    }
    if (data.containsKey('raw_json')) {
      context.handle(_rawJsonMeta,
          rawJson.isAcceptableOrUnknown(data['raw_json']!, _rawJsonMeta));
    } else if (isInserting) {
      context.missing(_rawJsonMeta);
    }
    if (data.containsKey('cached_at')) {
      context.handle(_cachedAtMeta,
          cachedAt.isAcceptableOrUnknown(data['cached_at']!, _cachedAtMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {accountId, id};
  @override
  CacheConversation map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return CacheConversation(
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      id: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}id'])!,
      selectedRepository: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}selected_repository']),
      title: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}title']),
      status: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}status']),
      sandboxId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}sandbox_id']),
      lastUpdatedAt: attachedDatabase.typeMapping.read(
          DriftSqlType.dateTime, data['${effectivePrefix}last_updated_at']),
      rawJson: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}raw_json'])!,
      cachedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}cached_at'])!,
    );
  }

  @override
  $CacheConversationsTable createAlias(String alias) {
    return $CacheConversationsTable(attachedDatabase, alias);
  }
}

class CacheConversation extends DataClass
    implements Insertable<CacheConversation> {
  final String accountId;
  final String id;
  final String? selectedRepository;
  final String? title;
  final String? status;
  final String? sandboxId;
  final DateTime? lastUpdatedAt;
  final String rawJson;
  final DateTime cachedAt;
  const CacheConversation(
      {required this.accountId,
      required this.id,
      this.selectedRepository,
      this.title,
      this.status,
      this.sandboxId,
      this.lastUpdatedAt,
      required this.rawJson,
      required this.cachedAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['account_id'] = Variable<String>(accountId);
    map['id'] = Variable<String>(id);
    if (!nullToAbsent || selectedRepository != null) {
      map['selected_repository'] = Variable<String>(selectedRepository);
    }
    if (!nullToAbsent || title != null) {
      map['title'] = Variable<String>(title);
    }
    if (!nullToAbsent || status != null) {
      map['status'] = Variable<String>(status);
    }
    if (!nullToAbsent || sandboxId != null) {
      map['sandbox_id'] = Variable<String>(sandboxId);
    }
    if (!nullToAbsent || lastUpdatedAt != null) {
      map['last_updated_at'] = Variable<DateTime>(lastUpdatedAt);
    }
    map['raw_json'] = Variable<String>(rawJson);
    map['cached_at'] = Variable<DateTime>(cachedAt);
    return map;
  }

  CacheConversationsCompanion toCompanion(bool nullToAbsent) {
    return CacheConversationsCompanion(
      accountId: Value(accountId),
      id: Value(id),
      selectedRepository: selectedRepository == null && nullToAbsent
          ? const Value.absent()
          : Value(selectedRepository),
      title:
          title == null && nullToAbsent ? const Value.absent() : Value(title),
      status:
          status == null && nullToAbsent ? const Value.absent() : Value(status),
      sandboxId: sandboxId == null && nullToAbsent
          ? const Value.absent()
          : Value(sandboxId),
      lastUpdatedAt: lastUpdatedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(lastUpdatedAt),
      rawJson: Value(rawJson),
      cachedAt: Value(cachedAt),
    );
  }

  factory CacheConversation.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return CacheConversation(
      accountId: serializer.fromJson<String>(json['accountId']),
      id: serializer.fromJson<String>(json['id']),
      selectedRepository:
          serializer.fromJson<String?>(json['selectedRepository']),
      title: serializer.fromJson<String?>(json['title']),
      status: serializer.fromJson<String?>(json['status']),
      sandboxId: serializer.fromJson<String?>(json['sandboxId']),
      lastUpdatedAt: serializer.fromJson<DateTime?>(json['lastUpdatedAt']),
      rawJson: serializer.fromJson<String>(json['rawJson']),
      cachedAt: serializer.fromJson<DateTime>(json['cachedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'accountId': serializer.toJson<String>(accountId),
      'id': serializer.toJson<String>(id),
      'selectedRepository': serializer.toJson<String?>(selectedRepository),
      'title': serializer.toJson<String?>(title),
      'status': serializer.toJson<String?>(status),
      'sandboxId': serializer.toJson<String?>(sandboxId),
      'lastUpdatedAt': serializer.toJson<DateTime?>(lastUpdatedAt),
      'rawJson': serializer.toJson<String>(rawJson),
      'cachedAt': serializer.toJson<DateTime>(cachedAt),
    };
  }

  CacheConversation copyWith(
          {String? accountId,
          String? id,
          Value<String?> selectedRepository = const Value.absent(),
          Value<String?> title = const Value.absent(),
          Value<String?> status = const Value.absent(),
          Value<String?> sandboxId = const Value.absent(),
          Value<DateTime?> lastUpdatedAt = const Value.absent(),
          String? rawJson,
          DateTime? cachedAt}) =>
      CacheConversation(
        accountId: accountId ?? this.accountId,
        id: id ?? this.id,
        selectedRepository: selectedRepository.present
            ? selectedRepository.value
            : this.selectedRepository,
        title: title.present ? title.value : this.title,
        status: status.present ? status.value : this.status,
        sandboxId: sandboxId.present ? sandboxId.value : this.sandboxId,
        lastUpdatedAt:
            lastUpdatedAt.present ? lastUpdatedAt.value : this.lastUpdatedAt,
        rawJson: rawJson ?? this.rawJson,
        cachedAt: cachedAt ?? this.cachedAt,
      );
  CacheConversation copyWithCompanion(CacheConversationsCompanion data) {
    return CacheConversation(
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      id: data.id.present ? data.id.value : this.id,
      selectedRepository: data.selectedRepository.present
          ? data.selectedRepository.value
          : this.selectedRepository,
      title: data.title.present ? data.title.value : this.title,
      status: data.status.present ? data.status.value : this.status,
      sandboxId: data.sandboxId.present ? data.sandboxId.value : this.sandboxId,
      lastUpdatedAt: data.lastUpdatedAt.present
          ? data.lastUpdatedAt.value
          : this.lastUpdatedAt,
      rawJson: data.rawJson.present ? data.rawJson.value : this.rawJson,
      cachedAt: data.cachedAt.present ? data.cachedAt.value : this.cachedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('CacheConversation(')
          ..write('accountId: $accountId, ')
          ..write('id: $id, ')
          ..write('selectedRepository: $selectedRepository, ')
          ..write('title: $title, ')
          ..write('status: $status, ')
          ..write('sandboxId: $sandboxId, ')
          ..write('lastUpdatedAt: $lastUpdatedAt, ')
          ..write('rawJson: $rawJson, ')
          ..write('cachedAt: $cachedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(accountId, id, selectedRepository, title,
      status, sandboxId, lastUpdatedAt, rawJson, cachedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CacheConversation &&
          other.accountId == this.accountId &&
          other.id == this.id &&
          other.selectedRepository == this.selectedRepository &&
          other.title == this.title &&
          other.status == this.status &&
          other.sandboxId == this.sandboxId &&
          other.lastUpdatedAt == this.lastUpdatedAt &&
          other.rawJson == this.rawJson &&
          other.cachedAt == this.cachedAt);
}

class CacheConversationsCompanion extends UpdateCompanion<CacheConversation> {
  final Value<String> accountId;
  final Value<String> id;
  final Value<String?> selectedRepository;
  final Value<String?> title;
  final Value<String?> status;
  final Value<String?> sandboxId;
  final Value<DateTime?> lastUpdatedAt;
  final Value<String> rawJson;
  final Value<DateTime> cachedAt;
  final Value<int> rowid;
  const CacheConversationsCompanion({
    this.accountId = const Value.absent(),
    this.id = const Value.absent(),
    this.selectedRepository = const Value.absent(),
    this.title = const Value.absent(),
    this.status = const Value.absent(),
    this.sandboxId = const Value.absent(),
    this.lastUpdatedAt = const Value.absent(),
    this.rawJson = const Value.absent(),
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  CacheConversationsCompanion.insert({
    required String accountId,
    required String id,
    this.selectedRepository = const Value.absent(),
    this.title = const Value.absent(),
    this.status = const Value.absent(),
    this.sandboxId = const Value.absent(),
    this.lastUpdatedAt = const Value.absent(),
    required String rawJson,
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : accountId = Value(accountId),
        id = Value(id),
        rawJson = Value(rawJson);
  static Insertable<CacheConversation> custom({
    Expression<String>? accountId,
    Expression<String>? id,
    Expression<String>? selectedRepository,
    Expression<String>? title,
    Expression<String>? status,
    Expression<String>? sandboxId,
    Expression<DateTime>? lastUpdatedAt,
    Expression<String>? rawJson,
    Expression<DateTime>? cachedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (accountId != null) 'account_id': accountId,
      if (id != null) 'id': id,
      if (selectedRepository != null) 'selected_repository': selectedRepository,
      if (title != null) 'title': title,
      if (status != null) 'status': status,
      if (sandboxId != null) 'sandbox_id': sandboxId,
      if (lastUpdatedAt != null) 'last_updated_at': lastUpdatedAt,
      if (rawJson != null) 'raw_json': rawJson,
      if (cachedAt != null) 'cached_at': cachedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  CacheConversationsCompanion copyWith(
      {Value<String>? accountId,
      Value<String>? id,
      Value<String?>? selectedRepository,
      Value<String?>? title,
      Value<String?>? status,
      Value<String?>? sandboxId,
      Value<DateTime?>? lastUpdatedAt,
      Value<String>? rawJson,
      Value<DateTime>? cachedAt,
      Value<int>? rowid}) {
    return CacheConversationsCompanion(
      accountId: accountId ?? this.accountId,
      id: id ?? this.id,
      selectedRepository: selectedRepository ?? this.selectedRepository,
      title: title ?? this.title,
      status: status ?? this.status,
      sandboxId: sandboxId ?? this.sandboxId,
      lastUpdatedAt: lastUpdatedAt ?? this.lastUpdatedAt,
      rawJson: rawJson ?? this.rawJson,
      cachedAt: cachedAt ?? this.cachedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (selectedRepository.present) {
      map['selected_repository'] = Variable<String>(selectedRepository.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (sandboxId.present) {
      map['sandbox_id'] = Variable<String>(sandboxId.value);
    }
    if (lastUpdatedAt.present) {
      map['last_updated_at'] = Variable<DateTime>(lastUpdatedAt.value);
    }
    if (rawJson.present) {
      map['raw_json'] = Variable<String>(rawJson.value);
    }
    if (cachedAt.present) {
      map['cached_at'] = Variable<DateTime>(cachedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('CacheConversationsCompanion(')
          ..write('accountId: $accountId, ')
          ..write('id: $id, ')
          ..write('selectedRepository: $selectedRepository, ')
          ..write('title: $title, ')
          ..write('status: $status, ')
          ..write('sandboxId: $sandboxId, ')
          ..write('lastUpdatedAt: $lastUpdatedAt, ')
          ..write('rawJson: $rawJson, ')
          ..write('cachedAt: $cachedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $CacheRepositoriesTable extends CacheRepositories
    with TableInfo<$CacheRepositoriesTable, CacheRepository> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $CacheRepositoriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _gitProviderMeta =
      const VerificationMeta('gitProvider');
  @override
  late final GeneratedColumn<String> gitProvider = GeneratedColumn<String>(
      'git_provider', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _fullNameMeta =
      const VerificationMeta('fullName');
  @override
  late final GeneratedColumn<String> fullName = GeneratedColumn<String>(
      'full_name', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _isPrivateMeta =
      const VerificationMeta('isPrivate');
  @override
  late final GeneratedColumn<bool> isPrivate = GeneratedColumn<bool>(
      'is_private', aliasedName, true,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints:
          GeneratedColumn.constraintIsAlways('CHECK ("is_private" IN (0, 1))'));
  static const VerificationMeta _descriptionMeta =
      const VerificationMeta('description');
  @override
  late final GeneratedColumn<String> description = GeneratedColumn<String>(
      'description', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _rawJsonMeta =
      const VerificationMeta('rawJson');
  @override
  late final GeneratedColumn<String> rawJson = GeneratedColumn<String>(
      'raw_json', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _cachedAtMeta =
      const VerificationMeta('cachedAt');
  @override
  late final GeneratedColumn<DateTime> cachedAt = GeneratedColumn<DateTime>(
      'cached_at', aliasedName, false,
      type: DriftSqlType.dateTime,
      requiredDuringInsert: false,
      clientDefault: DateTime.now);
  @override
  List<GeneratedColumn> get $columns => [
        accountId,
        gitProvider,
        fullName,
        isPrivate,
        description,
        rawJson,
        cachedAt
      ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'cache_repositories';
  @override
  VerificationContext validateIntegrity(Insertable<CacheRepository> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('git_provider')) {
      context.handle(
          _gitProviderMeta,
          gitProvider.isAcceptableOrUnknown(
              data['git_provider']!, _gitProviderMeta));
    } else if (isInserting) {
      context.missing(_gitProviderMeta);
    }
    if (data.containsKey('full_name')) {
      context.handle(_fullNameMeta,
          fullName.isAcceptableOrUnknown(data['full_name']!, _fullNameMeta));
    } else if (isInserting) {
      context.missing(_fullNameMeta);
    }
    if (data.containsKey('is_private')) {
      context.handle(_isPrivateMeta,
          isPrivate.isAcceptableOrUnknown(data['is_private']!, _isPrivateMeta));
    }
    if (data.containsKey('description')) {
      context.handle(
          _descriptionMeta,
          description.isAcceptableOrUnknown(
              data['description']!, _descriptionMeta));
    }
    if (data.containsKey('raw_json')) {
      context.handle(_rawJsonMeta,
          rawJson.isAcceptableOrUnknown(data['raw_json']!, _rawJsonMeta));
    } else if (isInserting) {
      context.missing(_rawJsonMeta);
    }
    if (data.containsKey('cached_at')) {
      context.handle(_cachedAtMeta,
          cachedAt.isAcceptableOrUnknown(data['cached_at']!, _cachedAtMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {accountId, gitProvider, fullName};
  @override
  CacheRepository map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return CacheRepository(
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      gitProvider: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}git_provider'])!,
      fullName: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}full_name'])!,
      isPrivate: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}is_private']),
      description: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}description']),
      rawJson: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}raw_json'])!,
      cachedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}cached_at'])!,
    );
  }

  @override
  $CacheRepositoriesTable createAlias(String alias) {
    return $CacheRepositoriesTable(attachedDatabase, alias);
  }
}

class CacheRepository extends DataClass implements Insertable<CacheRepository> {
  final String accountId;
  final String gitProvider;
  final String fullName;
  final bool? isPrivate;
  final String? description;
  final String rawJson;
  final DateTime cachedAt;
  const CacheRepository(
      {required this.accountId,
      required this.gitProvider,
      required this.fullName,
      this.isPrivate,
      this.description,
      required this.rawJson,
      required this.cachedAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['account_id'] = Variable<String>(accountId);
    map['git_provider'] = Variable<String>(gitProvider);
    map['full_name'] = Variable<String>(fullName);
    if (!nullToAbsent || isPrivate != null) {
      map['is_private'] = Variable<bool>(isPrivate);
    }
    if (!nullToAbsent || description != null) {
      map['description'] = Variable<String>(description);
    }
    map['raw_json'] = Variable<String>(rawJson);
    map['cached_at'] = Variable<DateTime>(cachedAt);
    return map;
  }

  CacheRepositoriesCompanion toCompanion(bool nullToAbsent) {
    return CacheRepositoriesCompanion(
      accountId: Value(accountId),
      gitProvider: Value(gitProvider),
      fullName: Value(fullName),
      isPrivate: isPrivate == null && nullToAbsent
          ? const Value.absent()
          : Value(isPrivate),
      description: description == null && nullToAbsent
          ? const Value.absent()
          : Value(description),
      rawJson: Value(rawJson),
      cachedAt: Value(cachedAt),
    );
  }

  factory CacheRepository.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return CacheRepository(
      accountId: serializer.fromJson<String>(json['accountId']),
      gitProvider: serializer.fromJson<String>(json['gitProvider']),
      fullName: serializer.fromJson<String>(json['fullName']),
      isPrivate: serializer.fromJson<bool?>(json['isPrivate']),
      description: serializer.fromJson<String?>(json['description']),
      rawJson: serializer.fromJson<String>(json['rawJson']),
      cachedAt: serializer.fromJson<DateTime>(json['cachedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'accountId': serializer.toJson<String>(accountId),
      'gitProvider': serializer.toJson<String>(gitProvider),
      'fullName': serializer.toJson<String>(fullName),
      'isPrivate': serializer.toJson<bool?>(isPrivate),
      'description': serializer.toJson<String?>(description),
      'rawJson': serializer.toJson<String>(rawJson),
      'cachedAt': serializer.toJson<DateTime>(cachedAt),
    };
  }

  CacheRepository copyWith(
          {String? accountId,
          String? gitProvider,
          String? fullName,
          Value<bool?> isPrivate = const Value.absent(),
          Value<String?> description = const Value.absent(),
          String? rawJson,
          DateTime? cachedAt}) =>
      CacheRepository(
        accountId: accountId ?? this.accountId,
        gitProvider: gitProvider ?? this.gitProvider,
        fullName: fullName ?? this.fullName,
        isPrivate: isPrivate.present ? isPrivate.value : this.isPrivate,
        description: description.present ? description.value : this.description,
        rawJson: rawJson ?? this.rawJson,
        cachedAt: cachedAt ?? this.cachedAt,
      );
  CacheRepository copyWithCompanion(CacheRepositoriesCompanion data) {
    return CacheRepository(
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      gitProvider:
          data.gitProvider.present ? data.gitProvider.value : this.gitProvider,
      fullName: data.fullName.present ? data.fullName.value : this.fullName,
      isPrivate: data.isPrivate.present ? data.isPrivate.value : this.isPrivate,
      description:
          data.description.present ? data.description.value : this.description,
      rawJson: data.rawJson.present ? data.rawJson.value : this.rawJson,
      cachedAt: data.cachedAt.present ? data.cachedAt.value : this.cachedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('CacheRepository(')
          ..write('accountId: $accountId, ')
          ..write('gitProvider: $gitProvider, ')
          ..write('fullName: $fullName, ')
          ..write('isPrivate: $isPrivate, ')
          ..write('description: $description, ')
          ..write('rawJson: $rawJson, ')
          ..write('cachedAt: $cachedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(accountId, gitProvider, fullName, isPrivate,
      description, rawJson, cachedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CacheRepository &&
          other.accountId == this.accountId &&
          other.gitProvider == this.gitProvider &&
          other.fullName == this.fullName &&
          other.isPrivate == this.isPrivate &&
          other.description == this.description &&
          other.rawJson == this.rawJson &&
          other.cachedAt == this.cachedAt);
}

class CacheRepositoriesCompanion extends UpdateCompanion<CacheRepository> {
  final Value<String> accountId;
  final Value<String> gitProvider;
  final Value<String> fullName;
  final Value<bool?> isPrivate;
  final Value<String?> description;
  final Value<String> rawJson;
  final Value<DateTime> cachedAt;
  final Value<int> rowid;
  const CacheRepositoriesCompanion({
    this.accountId = const Value.absent(),
    this.gitProvider = const Value.absent(),
    this.fullName = const Value.absent(),
    this.isPrivate = const Value.absent(),
    this.description = const Value.absent(),
    this.rawJson = const Value.absent(),
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  CacheRepositoriesCompanion.insert({
    required String accountId,
    required String gitProvider,
    required String fullName,
    this.isPrivate = const Value.absent(),
    this.description = const Value.absent(),
    required String rawJson,
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : accountId = Value(accountId),
        gitProvider = Value(gitProvider),
        fullName = Value(fullName),
        rawJson = Value(rawJson);
  static Insertable<CacheRepository> custom({
    Expression<String>? accountId,
    Expression<String>? gitProvider,
    Expression<String>? fullName,
    Expression<bool>? isPrivate,
    Expression<String>? description,
    Expression<String>? rawJson,
    Expression<DateTime>? cachedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (accountId != null) 'account_id': accountId,
      if (gitProvider != null) 'git_provider': gitProvider,
      if (fullName != null) 'full_name': fullName,
      if (isPrivate != null) 'is_private': isPrivate,
      if (description != null) 'description': description,
      if (rawJson != null) 'raw_json': rawJson,
      if (cachedAt != null) 'cached_at': cachedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  CacheRepositoriesCompanion copyWith(
      {Value<String>? accountId,
      Value<String>? gitProvider,
      Value<String>? fullName,
      Value<bool?>? isPrivate,
      Value<String?>? description,
      Value<String>? rawJson,
      Value<DateTime>? cachedAt,
      Value<int>? rowid}) {
    return CacheRepositoriesCompanion(
      accountId: accountId ?? this.accountId,
      gitProvider: gitProvider ?? this.gitProvider,
      fullName: fullName ?? this.fullName,
      isPrivate: isPrivate ?? this.isPrivate,
      description: description ?? this.description,
      rawJson: rawJson ?? this.rawJson,
      cachedAt: cachedAt ?? this.cachedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (gitProvider.present) {
      map['git_provider'] = Variable<String>(gitProvider.value);
    }
    if (fullName.present) {
      map['full_name'] = Variable<String>(fullName.value);
    }
    if (isPrivate.present) {
      map['is_private'] = Variable<bool>(isPrivate.value);
    }
    if (description.present) {
      map['description'] = Variable<String>(description.value);
    }
    if (rawJson.present) {
      map['raw_json'] = Variable<String>(rawJson.value);
    }
    if (cachedAt.present) {
      map['cached_at'] = Variable<DateTime>(cachedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('CacheRepositoriesCompanion(')
          ..write('accountId: $accountId, ')
          ..write('gitProvider: $gitProvider, ')
          ..write('fullName: $fullName, ')
          ..write('isPrivate: $isPrivate, ')
          ..write('description: $description, ')
          ..write('rawJson: $rawJson, ')
          ..write('cachedAt: $cachedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $CacheEventsTable extends CacheEvents
    with TableInfo<$CacheEventsTable, CacheEvent> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $CacheEventsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _conversationIdMeta =
      const VerificationMeta('conversationId');
  @override
  late final GeneratedColumn<String> conversationId = GeneratedColumn<String>(
      'conversation_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _eventIdMeta =
      const VerificationMeta('eventId');
  @override
  late final GeneratedColumn<String> eventId = GeneratedColumn<String>(
      'event_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _seqMeta = const VerificationMeta('seq');
  @override
  late final GeneratedColumn<int> seq = GeneratedColumn<int>(
      'seq', aliasedName, false,
      type: DriftSqlType.int, requiredDuringInsert: true);
  static const VerificationMeta _rawJsonMeta =
      const VerificationMeta('rawJson');
  @override
  late final GeneratedColumn<String> rawJson = GeneratedColumn<String>(
      'raw_json', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _cachedAtMeta =
      const VerificationMeta('cachedAt');
  @override
  late final GeneratedColumn<DateTime> cachedAt = GeneratedColumn<DateTime>(
      'cached_at', aliasedName, false,
      type: DriftSqlType.dateTime,
      requiredDuringInsert: false,
      clientDefault: DateTime.now);
  @override
  List<GeneratedColumn> get $columns =>
      [accountId, conversationId, eventId, seq, rawJson, cachedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'cache_events';
  @override
  VerificationContext validateIntegrity(Insertable<CacheEvent> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('conversation_id')) {
      context.handle(
          _conversationIdMeta,
          conversationId.isAcceptableOrUnknown(
              data['conversation_id']!, _conversationIdMeta));
    } else if (isInserting) {
      context.missing(_conversationIdMeta);
    }
    if (data.containsKey('event_id')) {
      context.handle(_eventIdMeta,
          eventId.isAcceptableOrUnknown(data['event_id']!, _eventIdMeta));
    } else if (isInserting) {
      context.missing(_eventIdMeta);
    }
    if (data.containsKey('seq')) {
      context.handle(
          _seqMeta, seq.isAcceptableOrUnknown(data['seq']!, _seqMeta));
    } else if (isInserting) {
      context.missing(_seqMeta);
    }
    if (data.containsKey('raw_json')) {
      context.handle(_rawJsonMeta,
          rawJson.isAcceptableOrUnknown(data['raw_json']!, _rawJsonMeta));
    } else if (isInserting) {
      context.missing(_rawJsonMeta);
    }
    if (data.containsKey('cached_at')) {
      context.handle(_cachedAtMeta,
          cachedAt.isAcceptableOrUnknown(data['cached_at']!, _cachedAtMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {accountId, conversationId, eventId};
  @override
  CacheEvent map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return CacheEvent(
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      conversationId: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}conversation_id'])!,
      eventId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}event_id'])!,
      seq: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}seq'])!,
      rawJson: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}raw_json'])!,
      cachedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}cached_at'])!,
    );
  }

  @override
  $CacheEventsTable createAlias(String alias) {
    return $CacheEventsTable(attachedDatabase, alias);
  }
}

class CacheEvent extends DataClass implements Insertable<CacheEvent> {
  final String accountId;
  final String conversationId;
  final String eventId;
  final int seq;
  final String rawJson;
  final DateTime cachedAt;
  const CacheEvent(
      {required this.accountId,
      required this.conversationId,
      required this.eventId,
      required this.seq,
      required this.rawJson,
      required this.cachedAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['account_id'] = Variable<String>(accountId);
    map['conversation_id'] = Variable<String>(conversationId);
    map['event_id'] = Variable<String>(eventId);
    map['seq'] = Variable<int>(seq);
    map['raw_json'] = Variable<String>(rawJson);
    map['cached_at'] = Variable<DateTime>(cachedAt);
    return map;
  }

  CacheEventsCompanion toCompanion(bool nullToAbsent) {
    return CacheEventsCompanion(
      accountId: Value(accountId),
      conversationId: Value(conversationId),
      eventId: Value(eventId),
      seq: Value(seq),
      rawJson: Value(rawJson),
      cachedAt: Value(cachedAt),
    );
  }

  factory CacheEvent.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return CacheEvent(
      accountId: serializer.fromJson<String>(json['accountId']),
      conversationId: serializer.fromJson<String>(json['conversationId']),
      eventId: serializer.fromJson<String>(json['eventId']),
      seq: serializer.fromJson<int>(json['seq']),
      rawJson: serializer.fromJson<String>(json['rawJson']),
      cachedAt: serializer.fromJson<DateTime>(json['cachedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'accountId': serializer.toJson<String>(accountId),
      'conversationId': serializer.toJson<String>(conversationId),
      'eventId': serializer.toJson<String>(eventId),
      'seq': serializer.toJson<int>(seq),
      'rawJson': serializer.toJson<String>(rawJson),
      'cachedAt': serializer.toJson<DateTime>(cachedAt),
    };
  }

  CacheEvent copyWith(
          {String? accountId,
          String? conversationId,
          String? eventId,
          int? seq,
          String? rawJson,
          DateTime? cachedAt}) =>
      CacheEvent(
        accountId: accountId ?? this.accountId,
        conversationId: conversationId ?? this.conversationId,
        eventId: eventId ?? this.eventId,
        seq: seq ?? this.seq,
        rawJson: rawJson ?? this.rawJson,
        cachedAt: cachedAt ?? this.cachedAt,
      );
  CacheEvent copyWithCompanion(CacheEventsCompanion data) {
    return CacheEvent(
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      conversationId: data.conversationId.present
          ? data.conversationId.value
          : this.conversationId,
      eventId: data.eventId.present ? data.eventId.value : this.eventId,
      seq: data.seq.present ? data.seq.value : this.seq,
      rawJson: data.rawJson.present ? data.rawJson.value : this.rawJson,
      cachedAt: data.cachedAt.present ? data.cachedAt.value : this.cachedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('CacheEvent(')
          ..write('accountId: $accountId, ')
          ..write('conversationId: $conversationId, ')
          ..write('eventId: $eventId, ')
          ..write('seq: $seq, ')
          ..write('rawJson: $rawJson, ')
          ..write('cachedAt: $cachedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(accountId, conversationId, eventId, seq, rawJson, cachedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CacheEvent &&
          other.accountId == this.accountId &&
          other.conversationId == this.conversationId &&
          other.eventId == this.eventId &&
          other.seq == this.seq &&
          other.rawJson == this.rawJson &&
          other.cachedAt == this.cachedAt);
}

class CacheEventsCompanion extends UpdateCompanion<CacheEvent> {
  final Value<String> accountId;
  final Value<String> conversationId;
  final Value<String> eventId;
  final Value<int> seq;
  final Value<String> rawJson;
  final Value<DateTime> cachedAt;
  final Value<int> rowid;
  const CacheEventsCompanion({
    this.accountId = const Value.absent(),
    this.conversationId = const Value.absent(),
    this.eventId = const Value.absent(),
    this.seq = const Value.absent(),
    this.rawJson = const Value.absent(),
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  CacheEventsCompanion.insert({
    required String accountId,
    required String conversationId,
    required String eventId,
    required int seq,
    required String rawJson,
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : accountId = Value(accountId),
        conversationId = Value(conversationId),
        eventId = Value(eventId),
        seq = Value(seq),
        rawJson = Value(rawJson);
  static Insertable<CacheEvent> custom({
    Expression<String>? accountId,
    Expression<String>? conversationId,
    Expression<String>? eventId,
    Expression<int>? seq,
    Expression<String>? rawJson,
    Expression<DateTime>? cachedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (accountId != null) 'account_id': accountId,
      if (conversationId != null) 'conversation_id': conversationId,
      if (eventId != null) 'event_id': eventId,
      if (seq != null) 'seq': seq,
      if (rawJson != null) 'raw_json': rawJson,
      if (cachedAt != null) 'cached_at': cachedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  CacheEventsCompanion copyWith(
      {Value<String>? accountId,
      Value<String>? conversationId,
      Value<String>? eventId,
      Value<int>? seq,
      Value<String>? rawJson,
      Value<DateTime>? cachedAt,
      Value<int>? rowid}) {
    return CacheEventsCompanion(
      accountId: accountId ?? this.accountId,
      conversationId: conversationId ?? this.conversationId,
      eventId: eventId ?? this.eventId,
      seq: seq ?? this.seq,
      rawJson: rawJson ?? this.rawJson,
      cachedAt: cachedAt ?? this.cachedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (conversationId.present) {
      map['conversation_id'] = Variable<String>(conversationId.value);
    }
    if (eventId.present) {
      map['event_id'] = Variable<String>(eventId.value);
    }
    if (seq.present) {
      map['seq'] = Variable<int>(seq.value);
    }
    if (rawJson.present) {
      map['raw_json'] = Variable<String>(rawJson.value);
    }
    if (cachedAt.present) {
      map['cached_at'] = Variable<DateTime>(cachedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('CacheEventsCompanion(')
          ..write('accountId: $accountId, ')
          ..write('conversationId: $conversationId, ')
          ..write('eventId: $eventId, ')
          ..write('seq: $seq, ')
          ..write('rawJson: $rawJson, ')
          ..write('cachedAt: $cachedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $CacheProfilesTable extends CacheProfiles
    with TableInfo<$CacheProfilesTable, CacheProfile> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $CacheProfilesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
      'name', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _rawJsonMeta =
      const VerificationMeta('rawJson');
  @override
  late final GeneratedColumn<String> rawJson = GeneratedColumn<String>(
      'raw_json', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _cachedAtMeta =
      const VerificationMeta('cachedAt');
  @override
  late final GeneratedColumn<DateTime> cachedAt = GeneratedColumn<DateTime>(
      'cached_at', aliasedName, false,
      type: DriftSqlType.dateTime,
      requiredDuringInsert: false,
      clientDefault: DateTime.now);
  @override
  List<GeneratedColumn> get $columns => [accountId, name, rawJson, cachedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'cache_profiles';
  @override
  VerificationContext validateIntegrity(Insertable<CacheProfile> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
          _nameMeta, name.isAcceptableOrUnknown(data['name']!, _nameMeta));
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('raw_json')) {
      context.handle(_rawJsonMeta,
          rawJson.isAcceptableOrUnknown(data['raw_json']!, _rawJsonMeta));
    } else if (isInserting) {
      context.missing(_rawJsonMeta);
    }
    if (data.containsKey('cached_at')) {
      context.handle(_cachedAtMeta,
          cachedAt.isAcceptableOrUnknown(data['cached_at']!, _cachedAtMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {accountId, name};
  @override
  CacheProfile map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return CacheProfile(
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      name: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}name'])!,
      rawJson: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}raw_json'])!,
      cachedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}cached_at'])!,
    );
  }

  @override
  $CacheProfilesTable createAlias(String alias) {
    return $CacheProfilesTable(attachedDatabase, alias);
  }
}

class CacheProfile extends DataClass implements Insertable<CacheProfile> {
  final String accountId;
  final String name;
  final String rawJson;
  final DateTime cachedAt;
  const CacheProfile(
      {required this.accountId,
      required this.name,
      required this.rawJson,
      required this.cachedAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['account_id'] = Variable<String>(accountId);
    map['name'] = Variable<String>(name);
    map['raw_json'] = Variable<String>(rawJson);
    map['cached_at'] = Variable<DateTime>(cachedAt);
    return map;
  }

  CacheProfilesCompanion toCompanion(bool nullToAbsent) {
    return CacheProfilesCompanion(
      accountId: Value(accountId),
      name: Value(name),
      rawJson: Value(rawJson),
      cachedAt: Value(cachedAt),
    );
  }

  factory CacheProfile.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return CacheProfile(
      accountId: serializer.fromJson<String>(json['accountId']),
      name: serializer.fromJson<String>(json['name']),
      rawJson: serializer.fromJson<String>(json['rawJson']),
      cachedAt: serializer.fromJson<DateTime>(json['cachedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'accountId': serializer.toJson<String>(accountId),
      'name': serializer.toJson<String>(name),
      'rawJson': serializer.toJson<String>(rawJson),
      'cachedAt': serializer.toJson<DateTime>(cachedAt),
    };
  }

  CacheProfile copyWith(
          {String? accountId,
          String? name,
          String? rawJson,
          DateTime? cachedAt}) =>
      CacheProfile(
        accountId: accountId ?? this.accountId,
        name: name ?? this.name,
        rawJson: rawJson ?? this.rawJson,
        cachedAt: cachedAt ?? this.cachedAt,
      );
  CacheProfile copyWithCompanion(CacheProfilesCompanion data) {
    return CacheProfile(
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      name: data.name.present ? data.name.value : this.name,
      rawJson: data.rawJson.present ? data.rawJson.value : this.rawJson,
      cachedAt: data.cachedAt.present ? data.cachedAt.value : this.cachedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('CacheProfile(')
          ..write('accountId: $accountId, ')
          ..write('name: $name, ')
          ..write('rawJson: $rawJson, ')
          ..write('cachedAt: $cachedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(accountId, name, rawJson, cachedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CacheProfile &&
          other.accountId == this.accountId &&
          other.name == this.name &&
          other.rawJson == this.rawJson &&
          other.cachedAt == this.cachedAt);
}

class CacheProfilesCompanion extends UpdateCompanion<CacheProfile> {
  final Value<String> accountId;
  final Value<String> name;
  final Value<String> rawJson;
  final Value<DateTime> cachedAt;
  final Value<int> rowid;
  const CacheProfilesCompanion({
    this.accountId = const Value.absent(),
    this.name = const Value.absent(),
    this.rawJson = const Value.absent(),
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  CacheProfilesCompanion.insert({
    required String accountId,
    required String name,
    required String rawJson,
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : accountId = Value(accountId),
        name = Value(name),
        rawJson = Value(rawJson);
  static Insertable<CacheProfile> custom({
    Expression<String>? accountId,
    Expression<String>? name,
    Expression<String>? rawJson,
    Expression<DateTime>? cachedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (accountId != null) 'account_id': accountId,
      if (name != null) 'name': name,
      if (rawJson != null) 'raw_json': rawJson,
      if (cachedAt != null) 'cached_at': cachedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  CacheProfilesCompanion copyWith(
      {Value<String>? accountId,
      Value<String>? name,
      Value<String>? rawJson,
      Value<DateTime>? cachedAt,
      Value<int>? rowid}) {
    return CacheProfilesCompanion(
      accountId: accountId ?? this.accountId,
      name: name ?? this.name,
      rawJson: rawJson ?? this.rawJson,
      cachedAt: cachedAt ?? this.cachedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (rawJson.present) {
      map['raw_json'] = Variable<String>(rawJson.value);
    }
    if (cachedAt.present) {
      map['cached_at'] = Variable<DateTime>(cachedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('CacheProfilesCompanion(')
          ..write('accountId: $accountId, ')
          ..write('name: $name, ')
          ..write('rawJson: $rawJson, ')
          ..write('cachedAt: $cachedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $CacheActiveProfileTable extends CacheActiveProfile
    with TableInfo<$CacheActiveProfileTable, CacheActiveProfileData> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $CacheActiveProfileTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
      'name', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  @override
  List<GeneratedColumn> get $columns => [accountId, name];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'cache_active_profile';
  @override
  VerificationContext validateIntegrity(
      Insertable<CacheActiveProfileData> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
          _nameMeta, name.isAcceptableOrUnknown(data['name']!, _nameMeta));
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {accountId};
  @override
  CacheActiveProfileData map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return CacheActiveProfileData(
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      name: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}name'])!,
    );
  }

  @override
  $CacheActiveProfileTable createAlias(String alias) {
    return $CacheActiveProfileTable(attachedDatabase, alias);
  }
}

class CacheActiveProfileData extends DataClass
    implements Insertable<CacheActiveProfileData> {
  final String accountId;
  final String name;
  const CacheActiveProfileData({required this.accountId, required this.name});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['account_id'] = Variable<String>(accountId);
    map['name'] = Variable<String>(name);
    return map;
  }

  CacheActiveProfileCompanion toCompanion(bool nullToAbsent) {
    return CacheActiveProfileCompanion(
      accountId: Value(accountId),
      name: Value(name),
    );
  }

  factory CacheActiveProfileData.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return CacheActiveProfileData(
      accountId: serializer.fromJson<String>(json['accountId']),
      name: serializer.fromJson<String>(json['name']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'accountId': serializer.toJson<String>(accountId),
      'name': serializer.toJson<String>(name),
    };
  }

  CacheActiveProfileData copyWith({String? accountId, String? name}) =>
      CacheActiveProfileData(
        accountId: accountId ?? this.accountId,
        name: name ?? this.name,
      );
  CacheActiveProfileData copyWithCompanion(CacheActiveProfileCompanion data) {
    return CacheActiveProfileData(
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      name: data.name.present ? data.name.value : this.name,
    );
  }

  @override
  String toString() {
    return (StringBuffer('CacheActiveProfileData(')
          ..write('accountId: $accountId, ')
          ..write('name: $name')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(accountId, name);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CacheActiveProfileData &&
          other.accountId == this.accountId &&
          other.name == this.name);
}

class CacheActiveProfileCompanion
    extends UpdateCompanion<CacheActiveProfileData> {
  final Value<String> accountId;
  final Value<String> name;
  final Value<int> rowid;
  const CacheActiveProfileCompanion({
    this.accountId = const Value.absent(),
    this.name = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  CacheActiveProfileCompanion.insert({
    required String accountId,
    required String name,
    this.rowid = const Value.absent(),
  })  : accountId = Value(accountId),
        name = Value(name);
  static Insertable<CacheActiveProfileData> custom({
    Expression<String>? accountId,
    Expression<String>? name,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (accountId != null) 'account_id': accountId,
      if (name != null) 'name': name,
      if (rowid != null) 'rowid': rowid,
    });
  }

  CacheActiveProfileCompanion copyWith(
      {Value<String>? accountId, Value<String>? name, Value<int>? rowid}) {
    return CacheActiveProfileCompanion(
      accountId: accountId ?? this.accountId,
      name: name ?? this.name,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('CacheActiveProfileCompanion(')
          ..write('accountId: $accountId, ')
          ..write('name: $name, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $CacheSettingsTable extends CacheSettings
    with TableInfo<$CacheSettingsTable, CacheSetting> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $CacheSettingsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _keyMeta = const VerificationMeta('key');
  @override
  late final GeneratedColumn<String> key = GeneratedColumn<String>(
      'key', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _rawJsonMeta =
      const VerificationMeta('rawJson');
  @override
  late final GeneratedColumn<String> rawJson = GeneratedColumn<String>(
      'raw_json', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _cachedAtMeta =
      const VerificationMeta('cachedAt');
  @override
  late final GeneratedColumn<DateTime> cachedAt = GeneratedColumn<DateTime>(
      'cached_at', aliasedName, false,
      type: DriftSqlType.dateTime,
      requiredDuringInsert: false,
      clientDefault: DateTime.now);
  @override
  List<GeneratedColumn> get $columns => [accountId, key, rawJson, cachedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'cache_settings';
  @override
  VerificationContext validateIntegrity(Insertable<CacheSetting> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('key')) {
      context.handle(
          _keyMeta, key.isAcceptableOrUnknown(data['key']!, _keyMeta));
    } else if (isInserting) {
      context.missing(_keyMeta);
    }
    if (data.containsKey('raw_json')) {
      context.handle(_rawJsonMeta,
          rawJson.isAcceptableOrUnknown(data['raw_json']!, _rawJsonMeta));
    } else if (isInserting) {
      context.missing(_rawJsonMeta);
    }
    if (data.containsKey('cached_at')) {
      context.handle(_cachedAtMeta,
          cachedAt.isAcceptableOrUnknown(data['cached_at']!, _cachedAtMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {accountId, key};
  @override
  CacheSetting map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return CacheSetting(
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      key: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}key'])!,
      rawJson: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}raw_json'])!,
      cachedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}cached_at'])!,
    );
  }

  @override
  $CacheSettingsTable createAlias(String alias) {
    return $CacheSettingsTable(attachedDatabase, alias);
  }
}

class CacheSetting extends DataClass implements Insertable<CacheSetting> {
  final String accountId;
  final String key;
  final String rawJson;
  final DateTime cachedAt;
  const CacheSetting(
      {required this.accountId,
      required this.key,
      required this.rawJson,
      required this.cachedAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['account_id'] = Variable<String>(accountId);
    map['key'] = Variable<String>(key);
    map['raw_json'] = Variable<String>(rawJson);
    map['cached_at'] = Variable<DateTime>(cachedAt);
    return map;
  }

  CacheSettingsCompanion toCompanion(bool nullToAbsent) {
    return CacheSettingsCompanion(
      accountId: Value(accountId),
      key: Value(key),
      rawJson: Value(rawJson),
      cachedAt: Value(cachedAt),
    );
  }

  factory CacheSetting.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return CacheSetting(
      accountId: serializer.fromJson<String>(json['accountId']),
      key: serializer.fromJson<String>(json['key']),
      rawJson: serializer.fromJson<String>(json['rawJson']),
      cachedAt: serializer.fromJson<DateTime>(json['cachedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'accountId': serializer.toJson<String>(accountId),
      'key': serializer.toJson<String>(key),
      'rawJson': serializer.toJson<String>(rawJson),
      'cachedAt': serializer.toJson<DateTime>(cachedAt),
    };
  }

  CacheSetting copyWith(
          {String? accountId,
          String? key,
          String? rawJson,
          DateTime? cachedAt}) =>
      CacheSetting(
        accountId: accountId ?? this.accountId,
        key: key ?? this.key,
        rawJson: rawJson ?? this.rawJson,
        cachedAt: cachedAt ?? this.cachedAt,
      );
  CacheSetting copyWithCompanion(CacheSettingsCompanion data) {
    return CacheSetting(
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      key: data.key.present ? data.key.value : this.key,
      rawJson: data.rawJson.present ? data.rawJson.value : this.rawJson,
      cachedAt: data.cachedAt.present ? data.cachedAt.value : this.cachedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('CacheSetting(')
          ..write('accountId: $accountId, ')
          ..write('key: $key, ')
          ..write('rawJson: $rawJson, ')
          ..write('cachedAt: $cachedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(accountId, key, rawJson, cachedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CacheSetting &&
          other.accountId == this.accountId &&
          other.key == this.key &&
          other.rawJson == this.rawJson &&
          other.cachedAt == this.cachedAt);
}

class CacheSettingsCompanion extends UpdateCompanion<CacheSetting> {
  final Value<String> accountId;
  final Value<String> key;
  final Value<String> rawJson;
  final Value<DateTime> cachedAt;
  final Value<int> rowid;
  const CacheSettingsCompanion({
    this.accountId = const Value.absent(),
    this.key = const Value.absent(),
    this.rawJson = const Value.absent(),
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  CacheSettingsCompanion.insert({
    required String accountId,
    required String key,
    required String rawJson,
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : accountId = Value(accountId),
        key = Value(key),
        rawJson = Value(rawJson);
  static Insertable<CacheSetting> custom({
    Expression<String>? accountId,
    Expression<String>? key,
    Expression<String>? rawJson,
    Expression<DateTime>? cachedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (accountId != null) 'account_id': accountId,
      if (key != null) 'key': key,
      if (rawJson != null) 'raw_json': rawJson,
      if (cachedAt != null) 'cached_at': cachedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  CacheSettingsCompanion copyWith(
      {Value<String>? accountId,
      Value<String>? key,
      Value<String>? rawJson,
      Value<DateTime>? cachedAt,
      Value<int>? rowid}) {
    return CacheSettingsCompanion(
      accountId: accountId ?? this.accountId,
      key: key ?? this.key,
      rawJson: rawJson ?? this.rawJson,
      cachedAt: cachedAt ?? this.cachedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (key.present) {
      map['key'] = Variable<String>(key.value);
    }
    if (rawJson.present) {
      map['raw_json'] = Variable<String>(rawJson.value);
    }
    if (cachedAt.present) {
      map['cached_at'] = Variable<DateTime>(cachedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('CacheSettingsCompanion(')
          ..write('accountId: $accountId, ')
          ..write('key: $key, ')
          ..write('rawJson: $rawJson, ')
          ..write('cachedAt: $cachedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $OutboxPromptsTable extends OutboxPrompts
    with TableInfo<$OutboxPromptsTable, OutboxPrompt> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $OutboxPromptsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<int> id = GeneratedColumn<int>(
      'id', aliasedName, false,
      hasAutoIncrement: true,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultConstraints:
          GeneratedColumn.constraintIsAlways('PRIMARY KEY AUTOINCREMENT'));
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _conversationIdMeta =
      const VerificationMeta('conversationId');
  @override
  late final GeneratedColumn<String> conversationId = GeneratedColumn<String>(
      'conversation_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _bodyMeta = const VerificationMeta('body');
  @override
  late final GeneratedColumn<String> body = GeneratedColumn<String>(
      'body', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _attachmentsJsonMeta =
      const VerificationMeta('attachmentsJson');
  @override
  late final GeneratedColumn<String> attachmentsJson = GeneratedColumn<String>(
      'attachments_json', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _createdAtMeta =
      const VerificationMeta('createdAt');
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
      'created_at', aliasedName, false,
      type: DriftSqlType.dateTime,
      requiredDuringInsert: false,
      clientDefault: DateTime.now);
  static const VerificationMeta _attemptsMeta =
      const VerificationMeta('attempts');
  @override
  late final GeneratedColumn<int> attempts = GeneratedColumn<int>(
      'attempts', aliasedName, false,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultValue: const Constant(0));
  static const VerificationMeta _lastErrorMeta =
      const VerificationMeta('lastError');
  @override
  late final GeneratedColumn<String> lastError = GeneratedColumn<String>(
      'last_error', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  @override
  List<GeneratedColumn> get $columns => [
        id,
        accountId,
        conversationId,
        body,
        attachmentsJson,
        createdAt,
        attempts,
        lastError
      ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'outbox_prompts';
  @override
  VerificationContext validateIntegrity(Insertable<OutboxPrompt> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    }
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('conversation_id')) {
      context.handle(
          _conversationIdMeta,
          conversationId.isAcceptableOrUnknown(
              data['conversation_id']!, _conversationIdMeta));
    } else if (isInserting) {
      context.missing(_conversationIdMeta);
    }
    if (data.containsKey('body')) {
      context.handle(
          _bodyMeta, body.isAcceptableOrUnknown(data['body']!, _bodyMeta));
    } else if (isInserting) {
      context.missing(_bodyMeta);
    }
    if (data.containsKey('attachments_json')) {
      context.handle(
          _attachmentsJsonMeta,
          attachmentsJson.isAcceptableOrUnknown(
              data['attachments_json']!, _attachmentsJsonMeta));
    }
    if (data.containsKey('created_at')) {
      context.handle(_createdAtMeta,
          createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta));
    }
    if (data.containsKey('attempts')) {
      context.handle(_attemptsMeta,
          attempts.isAcceptableOrUnknown(data['attempts']!, _attemptsMeta));
    }
    if (data.containsKey('last_error')) {
      context.handle(_lastErrorMeta,
          lastError.isAcceptableOrUnknown(data['last_error']!, _lastErrorMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  OutboxPrompt map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return OutboxPrompt(
      id: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}id'])!,
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      conversationId: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}conversation_id'])!,
      body: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}body'])!,
      attachmentsJson: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}attachments_json']),
      createdAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}created_at'])!,
      attempts: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}attempts'])!,
      lastError: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}last_error']),
    );
  }

  @override
  $OutboxPromptsTable createAlias(String alias) {
    return $OutboxPromptsTable(attachedDatabase, alias);
  }
}

class OutboxPrompt extends DataClass implements Insertable<OutboxPrompt> {
  final int id;
  final String accountId;
  final String conversationId;
  final String body;
  final String? attachmentsJson;
  final DateTime createdAt;
  final int attempts;
  final String? lastError;
  const OutboxPrompt(
      {required this.id,
      required this.accountId,
      required this.conversationId,
      required this.body,
      this.attachmentsJson,
      required this.createdAt,
      required this.attempts,
      this.lastError});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<int>(id);
    map['account_id'] = Variable<String>(accountId);
    map['conversation_id'] = Variable<String>(conversationId);
    map['body'] = Variable<String>(body);
    if (!nullToAbsent || attachmentsJson != null) {
      map['attachments_json'] = Variable<String>(attachmentsJson);
    }
    map['created_at'] = Variable<DateTime>(createdAt);
    map['attempts'] = Variable<int>(attempts);
    if (!nullToAbsent || lastError != null) {
      map['last_error'] = Variable<String>(lastError);
    }
    return map;
  }

  OutboxPromptsCompanion toCompanion(bool nullToAbsent) {
    return OutboxPromptsCompanion(
      id: Value(id),
      accountId: Value(accountId),
      conversationId: Value(conversationId),
      body: Value(body),
      attachmentsJson: attachmentsJson == null && nullToAbsent
          ? const Value.absent()
          : Value(attachmentsJson),
      createdAt: Value(createdAt),
      attempts: Value(attempts),
      lastError: lastError == null && nullToAbsent
          ? const Value.absent()
          : Value(lastError),
    );
  }

  factory OutboxPrompt.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return OutboxPrompt(
      id: serializer.fromJson<int>(json['id']),
      accountId: serializer.fromJson<String>(json['accountId']),
      conversationId: serializer.fromJson<String>(json['conversationId']),
      body: serializer.fromJson<String>(json['body']),
      attachmentsJson: serializer.fromJson<String?>(json['attachmentsJson']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
      attempts: serializer.fromJson<int>(json['attempts']),
      lastError: serializer.fromJson<String?>(json['lastError']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<int>(id),
      'accountId': serializer.toJson<String>(accountId),
      'conversationId': serializer.toJson<String>(conversationId),
      'body': serializer.toJson<String>(body),
      'attachmentsJson': serializer.toJson<String?>(attachmentsJson),
      'createdAt': serializer.toJson<DateTime>(createdAt),
      'attempts': serializer.toJson<int>(attempts),
      'lastError': serializer.toJson<String?>(lastError),
    };
  }

  OutboxPrompt copyWith(
          {int? id,
          String? accountId,
          String? conversationId,
          String? body,
          Value<String?> attachmentsJson = const Value.absent(),
          DateTime? createdAt,
          int? attempts,
          Value<String?> lastError = const Value.absent()}) =>
      OutboxPrompt(
        id: id ?? this.id,
        accountId: accountId ?? this.accountId,
        conversationId: conversationId ?? this.conversationId,
        body: body ?? this.body,
        attachmentsJson: attachmentsJson.present
            ? attachmentsJson.value
            : this.attachmentsJson,
        createdAt: createdAt ?? this.createdAt,
        attempts: attempts ?? this.attempts,
        lastError: lastError.present ? lastError.value : this.lastError,
      );
  OutboxPrompt copyWithCompanion(OutboxPromptsCompanion data) {
    return OutboxPrompt(
      id: data.id.present ? data.id.value : this.id,
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      conversationId: data.conversationId.present
          ? data.conversationId.value
          : this.conversationId,
      body: data.body.present ? data.body.value : this.body,
      attachmentsJson: data.attachmentsJson.present
          ? data.attachmentsJson.value
          : this.attachmentsJson,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      attempts: data.attempts.present ? data.attempts.value : this.attempts,
      lastError: data.lastError.present ? data.lastError.value : this.lastError,
    );
  }

  @override
  String toString() {
    return (StringBuffer('OutboxPrompt(')
          ..write('id: $id, ')
          ..write('accountId: $accountId, ')
          ..write('conversationId: $conversationId, ')
          ..write('body: $body, ')
          ..write('attachmentsJson: $attachmentsJson, ')
          ..write('createdAt: $createdAt, ')
          ..write('attempts: $attempts, ')
          ..write('lastError: $lastError')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(id, accountId, conversationId, body,
      attachmentsJson, createdAt, attempts, lastError);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is OutboxPrompt &&
          other.id == this.id &&
          other.accountId == this.accountId &&
          other.conversationId == this.conversationId &&
          other.body == this.body &&
          other.attachmentsJson == this.attachmentsJson &&
          other.createdAt == this.createdAt &&
          other.attempts == this.attempts &&
          other.lastError == this.lastError);
}

class OutboxPromptsCompanion extends UpdateCompanion<OutboxPrompt> {
  final Value<int> id;
  final Value<String> accountId;
  final Value<String> conversationId;
  final Value<String> body;
  final Value<String?> attachmentsJson;
  final Value<DateTime> createdAt;
  final Value<int> attempts;
  final Value<String?> lastError;
  const OutboxPromptsCompanion({
    this.id = const Value.absent(),
    this.accountId = const Value.absent(),
    this.conversationId = const Value.absent(),
    this.body = const Value.absent(),
    this.attachmentsJson = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.attempts = const Value.absent(),
    this.lastError = const Value.absent(),
  });
  OutboxPromptsCompanion.insert({
    this.id = const Value.absent(),
    required String accountId,
    required String conversationId,
    required String body,
    this.attachmentsJson = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.attempts = const Value.absent(),
    this.lastError = const Value.absent(),
  })  : accountId = Value(accountId),
        conversationId = Value(conversationId),
        body = Value(body);
  static Insertable<OutboxPrompt> custom({
    Expression<int>? id,
    Expression<String>? accountId,
    Expression<String>? conversationId,
    Expression<String>? body,
    Expression<String>? attachmentsJson,
    Expression<DateTime>? createdAt,
    Expression<int>? attempts,
    Expression<String>? lastError,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (accountId != null) 'account_id': accountId,
      if (conversationId != null) 'conversation_id': conversationId,
      if (body != null) 'body': body,
      if (attachmentsJson != null) 'attachments_json': attachmentsJson,
      if (createdAt != null) 'created_at': createdAt,
      if (attempts != null) 'attempts': attempts,
      if (lastError != null) 'last_error': lastError,
    });
  }

  OutboxPromptsCompanion copyWith(
      {Value<int>? id,
      Value<String>? accountId,
      Value<String>? conversationId,
      Value<String>? body,
      Value<String?>? attachmentsJson,
      Value<DateTime>? createdAt,
      Value<int>? attempts,
      Value<String?>? lastError}) {
    return OutboxPromptsCompanion(
      id: id ?? this.id,
      accountId: accountId ?? this.accountId,
      conversationId: conversationId ?? this.conversationId,
      body: body ?? this.body,
      attachmentsJson: attachmentsJson ?? this.attachmentsJson,
      createdAt: createdAt ?? this.createdAt,
      attempts: attempts ?? this.attempts,
      lastError: lastError ?? this.lastError,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<int>(id.value);
    }
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (conversationId.present) {
      map['conversation_id'] = Variable<String>(conversationId.value);
    }
    if (body.present) {
      map['body'] = Variable<String>(body.value);
    }
    if (attachmentsJson.present) {
      map['attachments_json'] = Variable<String>(attachmentsJson.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (attempts.present) {
      map['attempts'] = Variable<int>(attempts.value);
    }
    if (lastError.present) {
      map['last_error'] = Variable<String>(lastError.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('OutboxPromptsCompanion(')
          ..write('id: $id, ')
          ..write('accountId: $accountId, ')
          ..write('conversationId: $conversationId, ')
          ..write('body: $body, ')
          ..write('attachmentsJson: $attachmentsJson, ')
          ..write('createdAt: $createdAt, ')
          ..write('attempts: $attempts, ')
          ..write('lastError: $lastError')
          ..write(')'))
        .toString();
  }
}

class $LocalModelsTable extends LocalModels
    with TableInfo<$LocalModelsTable, LocalModel> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalModelsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
      'id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _pathMeta = const VerificationMeta('path');
  @override
  late final GeneratedColumn<String> path = GeneratedColumn<String>(
      'path', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _bytesMeta = const VerificationMeta('bytes');
  @override
  late final GeneratedColumn<int> bytes = GeneratedColumn<int>(
      'bytes', aliasedName, false,
      type: DriftSqlType.int, requiredDuringInsert: true);
  static const VerificationMeta _sha256Meta = const VerificationMeta('sha256');
  @override
  late final GeneratedColumn<String> sha256 = GeneratedColumn<String>(
      'sha256', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
      'status', aliasedName, false,
      type: DriftSqlType.string,
      requiredDuringInsert: false,
      defaultValue: const Constant('downloaded'));
  static const VerificationMeta _downloadedAtMeta =
      const VerificationMeta('downloadedAt');
  @override
  late final GeneratedColumn<DateTime> downloadedAt = GeneratedColumn<DateTime>(
      'downloaded_at', aliasedName, false,
      type: DriftSqlType.dateTime,
      requiredDuringInsert: false,
      clientDefault: DateTime.now);
  @override
  List<GeneratedColumn> get $columns =>
      [id, path, bytes, sha256, status, downloadedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_models';
  @override
  VerificationContext validateIntegrity(Insertable<LocalModel> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('path')) {
      context.handle(
          _pathMeta, path.isAcceptableOrUnknown(data['path']!, _pathMeta));
    } else if (isInserting) {
      context.missing(_pathMeta);
    }
    if (data.containsKey('bytes')) {
      context.handle(
          _bytesMeta, bytes.isAcceptableOrUnknown(data['bytes']!, _bytesMeta));
    } else if (isInserting) {
      context.missing(_bytesMeta);
    }
    if (data.containsKey('sha256')) {
      context.handle(_sha256Meta,
          sha256.isAcceptableOrUnknown(data['sha256']!, _sha256Meta));
    } else if (isInserting) {
      context.missing(_sha256Meta);
    }
    if (data.containsKey('status')) {
      context.handle(_statusMeta,
          status.isAcceptableOrUnknown(data['status']!, _statusMeta));
    }
    if (data.containsKey('downloaded_at')) {
      context.handle(
          _downloadedAtMeta,
          downloadedAt.isAcceptableOrUnknown(
              data['downloaded_at']!, _downloadedAtMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  LocalModel map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalModel(
      id: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}id'])!,
      path: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}path'])!,
      bytes: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}bytes'])!,
      sha256: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}sha256'])!,
      status: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}status'])!,
      downloadedAt: attachedDatabase.typeMapping.read(
          DriftSqlType.dateTime, data['${effectivePrefix}downloaded_at'])!,
    );
  }

  @override
  $LocalModelsTable createAlias(String alias) {
    return $LocalModelsTable(attachedDatabase, alias);
  }
}

class LocalModel extends DataClass implements Insertable<LocalModel> {
  final String id;
  final String path;
  final int bytes;
  final String sha256;
  final String status;
  final DateTime downloadedAt;
  const LocalModel(
      {required this.id,
      required this.path,
      required this.bytes,
      required this.sha256,
      required this.status,
      required this.downloadedAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['path'] = Variable<String>(path);
    map['bytes'] = Variable<int>(bytes);
    map['sha256'] = Variable<String>(sha256);
    map['status'] = Variable<String>(status);
    map['downloaded_at'] = Variable<DateTime>(downloadedAt);
    return map;
  }

  LocalModelsCompanion toCompanion(bool nullToAbsent) {
    return LocalModelsCompanion(
      id: Value(id),
      path: Value(path),
      bytes: Value(bytes),
      sha256: Value(sha256),
      status: Value(status),
      downloadedAt: Value(downloadedAt),
    );
  }

  factory LocalModel.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalModel(
      id: serializer.fromJson<String>(json['id']),
      path: serializer.fromJson<String>(json['path']),
      bytes: serializer.fromJson<int>(json['bytes']),
      sha256: serializer.fromJson<String>(json['sha256']),
      status: serializer.fromJson<String>(json['status']),
      downloadedAt: serializer.fromJson<DateTime>(json['downloadedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'path': serializer.toJson<String>(path),
      'bytes': serializer.toJson<int>(bytes),
      'sha256': serializer.toJson<String>(sha256),
      'status': serializer.toJson<String>(status),
      'downloadedAt': serializer.toJson<DateTime>(downloadedAt),
    };
  }

  LocalModel copyWith(
          {String? id,
          String? path,
          int? bytes,
          String? sha256,
          String? status,
          DateTime? downloadedAt}) =>
      LocalModel(
        id: id ?? this.id,
        path: path ?? this.path,
        bytes: bytes ?? this.bytes,
        sha256: sha256 ?? this.sha256,
        status: status ?? this.status,
        downloadedAt: downloadedAt ?? this.downloadedAt,
      );
  LocalModel copyWithCompanion(LocalModelsCompanion data) {
    return LocalModel(
      id: data.id.present ? data.id.value : this.id,
      path: data.path.present ? data.path.value : this.path,
      bytes: data.bytes.present ? data.bytes.value : this.bytes,
      sha256: data.sha256.present ? data.sha256.value : this.sha256,
      status: data.status.present ? data.status.value : this.status,
      downloadedAt: data.downloadedAt.present
          ? data.downloadedAt.value
          : this.downloadedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalModel(')
          ..write('id: $id, ')
          ..write('path: $path, ')
          ..write('bytes: $bytes, ')
          ..write('sha256: $sha256, ')
          ..write('status: $status, ')
          ..write('downloadedAt: $downloadedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, path, bytes, sha256, status, downloadedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalModel &&
          other.id == this.id &&
          other.path == this.path &&
          other.bytes == this.bytes &&
          other.sha256 == this.sha256 &&
          other.status == this.status &&
          other.downloadedAt == this.downloadedAt);
}

class LocalModelsCompanion extends UpdateCompanion<LocalModel> {
  final Value<String> id;
  final Value<String> path;
  final Value<int> bytes;
  final Value<String> sha256;
  final Value<String> status;
  final Value<DateTime> downloadedAt;
  final Value<int> rowid;
  const LocalModelsCompanion({
    this.id = const Value.absent(),
    this.path = const Value.absent(),
    this.bytes = const Value.absent(),
    this.sha256 = const Value.absent(),
    this.status = const Value.absent(),
    this.downloadedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  LocalModelsCompanion.insert({
    required String id,
    required String path,
    required int bytes,
    required String sha256,
    this.status = const Value.absent(),
    this.downloadedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : id = Value(id),
        path = Value(path),
        bytes = Value(bytes),
        sha256 = Value(sha256);
  static Insertable<LocalModel> custom({
    Expression<String>? id,
    Expression<String>? path,
    Expression<int>? bytes,
    Expression<String>? sha256,
    Expression<String>? status,
    Expression<DateTime>? downloadedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (path != null) 'path': path,
      if (bytes != null) 'bytes': bytes,
      if (sha256 != null) 'sha256': sha256,
      if (status != null) 'status': status,
      if (downloadedAt != null) 'downloaded_at': downloadedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  LocalModelsCompanion copyWith(
      {Value<String>? id,
      Value<String>? path,
      Value<int>? bytes,
      Value<String>? sha256,
      Value<String>? status,
      Value<DateTime>? downloadedAt,
      Value<int>? rowid}) {
    return LocalModelsCompanion(
      id: id ?? this.id,
      path: path ?? this.path,
      bytes: bytes ?? this.bytes,
      sha256: sha256 ?? this.sha256,
      status: status ?? this.status,
      downloadedAt: downloadedAt ?? this.downloadedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (path.present) {
      map['path'] = Variable<String>(path.value);
    }
    if (bytes.present) {
      map['bytes'] = Variable<int>(bytes.value);
    }
    if (sha256.present) {
      map['sha256'] = Variable<String>(sha256.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (downloadedAt.present) {
      map['downloaded_at'] = Variable<DateTime>(downloadedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalModelsCompanion(')
          ..write('id: $id, ')
          ..write('path: $path, ')
          ..write('bytes: $bytes, ')
          ..write('sha256: $sha256, ')
          ..write('status: $status, ')
          ..write('downloadedAt: $downloadedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $OfflineProjectsTable extends OfflineProjects
    with TableInfo<$OfflineProjectsTable, OfflineProject> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $OfflineProjectsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _repoKeyMeta =
      const VerificationMeta('repoKey');
  @override
  late final GeneratedColumn<String> repoKey = GeneratedColumn<String>(
      'repo_key', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _rootPathMeta =
      const VerificationMeta('rootPath');
  @override
  late final GeneratedColumn<String> rootPath = GeneratedColumn<String>(
      'root_path', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _fileCountMeta =
      const VerificationMeta('fileCount');
  @override
  late final GeneratedColumn<int> fileCount = GeneratedColumn<int>(
      'file_count', aliasedName, false,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultValue: const Constant(0));
  static const VerificationMeta _bytesMeta = const VerificationMeta('bytes');
  @override
  late final GeneratedColumn<int> bytes = GeneratedColumn<int>(
      'bytes', aliasedName, false,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultValue: const Constant(0));
  static const VerificationMeta _syncedAtMeta =
      const VerificationMeta('syncedAt');
  @override
  late final GeneratedColumn<DateTime> syncedAt = GeneratedColumn<DateTime>(
      'synced_at', aliasedName, false,
      type: DriftSqlType.dateTime,
      requiredDuringInsert: false,
      clientDefault: DateTime.now);
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
      'status', aliasedName, false,
      type: DriftSqlType.string,
      requiredDuringInsert: false,
      defaultValue: const Constant('ready'));
  @override
  List<GeneratedColumn> get $columns =>
      [accountId, repoKey, rootPath, fileCount, bytes, syncedAt, status];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'offline_projects';
  @override
  VerificationContext validateIntegrity(Insertable<OfflineProject> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('repo_key')) {
      context.handle(_repoKeyMeta,
          repoKey.isAcceptableOrUnknown(data['repo_key']!, _repoKeyMeta));
    } else if (isInserting) {
      context.missing(_repoKeyMeta);
    }
    if (data.containsKey('root_path')) {
      context.handle(_rootPathMeta,
          rootPath.isAcceptableOrUnknown(data['root_path']!, _rootPathMeta));
    } else if (isInserting) {
      context.missing(_rootPathMeta);
    }
    if (data.containsKey('file_count')) {
      context.handle(_fileCountMeta,
          fileCount.isAcceptableOrUnknown(data['file_count']!, _fileCountMeta));
    }
    if (data.containsKey('bytes')) {
      context.handle(
          _bytesMeta, bytes.isAcceptableOrUnknown(data['bytes']!, _bytesMeta));
    }
    if (data.containsKey('synced_at')) {
      context.handle(_syncedAtMeta,
          syncedAt.isAcceptableOrUnknown(data['synced_at']!, _syncedAtMeta));
    }
    if (data.containsKey('status')) {
      context.handle(_statusMeta,
          status.isAcceptableOrUnknown(data['status']!, _statusMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {accountId, repoKey};
  @override
  OfflineProject map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return OfflineProject(
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      repoKey: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}repo_key'])!,
      rootPath: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}root_path'])!,
      fileCount: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}file_count'])!,
      bytes: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}bytes'])!,
      syncedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}synced_at'])!,
      status: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}status'])!,
    );
  }

  @override
  $OfflineProjectsTable createAlias(String alias) {
    return $OfflineProjectsTable(attachedDatabase, alias);
  }
}

class OfflineProject extends DataClass implements Insertable<OfflineProject> {
  final String accountId;
  final String repoKey;
  final String rootPath;
  final int fileCount;
  final int bytes;
  final DateTime syncedAt;
  final String status;
  const OfflineProject(
      {required this.accountId,
      required this.repoKey,
      required this.rootPath,
      required this.fileCount,
      required this.bytes,
      required this.syncedAt,
      required this.status});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['account_id'] = Variable<String>(accountId);
    map['repo_key'] = Variable<String>(repoKey);
    map['root_path'] = Variable<String>(rootPath);
    map['file_count'] = Variable<int>(fileCount);
    map['bytes'] = Variable<int>(bytes);
    map['synced_at'] = Variable<DateTime>(syncedAt);
    map['status'] = Variable<String>(status);
    return map;
  }

  OfflineProjectsCompanion toCompanion(bool nullToAbsent) {
    return OfflineProjectsCompanion(
      accountId: Value(accountId),
      repoKey: Value(repoKey),
      rootPath: Value(rootPath),
      fileCount: Value(fileCount),
      bytes: Value(bytes),
      syncedAt: Value(syncedAt),
      status: Value(status),
    );
  }

  factory OfflineProject.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return OfflineProject(
      accountId: serializer.fromJson<String>(json['accountId']),
      repoKey: serializer.fromJson<String>(json['repoKey']),
      rootPath: serializer.fromJson<String>(json['rootPath']),
      fileCount: serializer.fromJson<int>(json['fileCount']),
      bytes: serializer.fromJson<int>(json['bytes']),
      syncedAt: serializer.fromJson<DateTime>(json['syncedAt']),
      status: serializer.fromJson<String>(json['status']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'accountId': serializer.toJson<String>(accountId),
      'repoKey': serializer.toJson<String>(repoKey),
      'rootPath': serializer.toJson<String>(rootPath),
      'fileCount': serializer.toJson<int>(fileCount),
      'bytes': serializer.toJson<int>(bytes),
      'syncedAt': serializer.toJson<DateTime>(syncedAt),
      'status': serializer.toJson<String>(status),
    };
  }

  OfflineProject copyWith(
          {String? accountId,
          String? repoKey,
          String? rootPath,
          int? fileCount,
          int? bytes,
          DateTime? syncedAt,
          String? status}) =>
      OfflineProject(
        accountId: accountId ?? this.accountId,
        repoKey: repoKey ?? this.repoKey,
        rootPath: rootPath ?? this.rootPath,
        fileCount: fileCount ?? this.fileCount,
        bytes: bytes ?? this.bytes,
        syncedAt: syncedAt ?? this.syncedAt,
        status: status ?? this.status,
      );
  OfflineProject copyWithCompanion(OfflineProjectsCompanion data) {
    return OfflineProject(
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      repoKey: data.repoKey.present ? data.repoKey.value : this.repoKey,
      rootPath: data.rootPath.present ? data.rootPath.value : this.rootPath,
      fileCount: data.fileCount.present ? data.fileCount.value : this.fileCount,
      bytes: data.bytes.present ? data.bytes.value : this.bytes,
      syncedAt: data.syncedAt.present ? data.syncedAt.value : this.syncedAt,
      status: data.status.present ? data.status.value : this.status,
    );
  }

  @override
  String toString() {
    return (StringBuffer('OfflineProject(')
          ..write('accountId: $accountId, ')
          ..write('repoKey: $repoKey, ')
          ..write('rootPath: $rootPath, ')
          ..write('fileCount: $fileCount, ')
          ..write('bytes: $bytes, ')
          ..write('syncedAt: $syncedAt, ')
          ..write('status: $status')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
      accountId, repoKey, rootPath, fileCount, bytes, syncedAt, status);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is OfflineProject &&
          other.accountId == this.accountId &&
          other.repoKey == this.repoKey &&
          other.rootPath == this.rootPath &&
          other.fileCount == this.fileCount &&
          other.bytes == this.bytes &&
          other.syncedAt == this.syncedAt &&
          other.status == this.status);
}

class OfflineProjectsCompanion extends UpdateCompanion<OfflineProject> {
  final Value<String> accountId;
  final Value<String> repoKey;
  final Value<String> rootPath;
  final Value<int> fileCount;
  final Value<int> bytes;
  final Value<DateTime> syncedAt;
  final Value<String> status;
  final Value<int> rowid;
  const OfflineProjectsCompanion({
    this.accountId = const Value.absent(),
    this.repoKey = const Value.absent(),
    this.rootPath = const Value.absent(),
    this.fileCount = const Value.absent(),
    this.bytes = const Value.absent(),
    this.syncedAt = const Value.absent(),
    this.status = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  OfflineProjectsCompanion.insert({
    required String accountId,
    required String repoKey,
    required String rootPath,
    this.fileCount = const Value.absent(),
    this.bytes = const Value.absent(),
    this.syncedAt = const Value.absent(),
    this.status = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : accountId = Value(accountId),
        repoKey = Value(repoKey),
        rootPath = Value(rootPath);
  static Insertable<OfflineProject> custom({
    Expression<String>? accountId,
    Expression<String>? repoKey,
    Expression<String>? rootPath,
    Expression<int>? fileCount,
    Expression<int>? bytes,
    Expression<DateTime>? syncedAt,
    Expression<String>? status,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (accountId != null) 'account_id': accountId,
      if (repoKey != null) 'repo_key': repoKey,
      if (rootPath != null) 'root_path': rootPath,
      if (fileCount != null) 'file_count': fileCount,
      if (bytes != null) 'bytes': bytes,
      if (syncedAt != null) 'synced_at': syncedAt,
      if (status != null) 'status': status,
      if (rowid != null) 'rowid': rowid,
    });
  }

  OfflineProjectsCompanion copyWith(
      {Value<String>? accountId,
      Value<String>? repoKey,
      Value<String>? rootPath,
      Value<int>? fileCount,
      Value<int>? bytes,
      Value<DateTime>? syncedAt,
      Value<String>? status,
      Value<int>? rowid}) {
    return OfflineProjectsCompanion(
      accountId: accountId ?? this.accountId,
      repoKey: repoKey ?? this.repoKey,
      rootPath: rootPath ?? this.rootPath,
      fileCount: fileCount ?? this.fileCount,
      bytes: bytes ?? this.bytes,
      syncedAt: syncedAt ?? this.syncedAt,
      status: status ?? this.status,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (repoKey.present) {
      map['repo_key'] = Variable<String>(repoKey.value);
    }
    if (rootPath.present) {
      map['root_path'] = Variable<String>(rootPath.value);
    }
    if (fileCount.present) {
      map['file_count'] = Variable<int>(fileCount.value);
    }
    if (bytes.present) {
      map['bytes'] = Variable<int>(bytes.value);
    }
    if (syncedAt.present) {
      map['synced_at'] = Variable<DateTime>(syncedAt.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('OfflineProjectsCompanion(')
          ..write('accountId: $accountId, ')
          ..write('repoKey: $repoKey, ')
          ..write('rootPath: $rootPath, ')
          ..write('fileCount: $fileCount, ')
          ..write('bytes: $bytes, ')
          ..write('syncedAt: $syncedAt, ')
          ..write('status: $status, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $OfflineEditReposTable extends OfflineEditRepos
    with TableInfo<$OfflineEditReposTable, OfflineEditRepo> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $OfflineEditReposTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _repoKeyMeta =
      const VerificationMeta('repoKey');
  @override
  late final GeneratedColumn<String> repoKey = GeneratedColumn<String>(
      'repo_key', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _rootPathMeta =
      const VerificationMeta('rootPath');
  @override
  late final GeneratedColumn<String> rootPath = GeneratedColumn<String>(
      'root_path', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _branchMeta = const VerificationMeta('branch');
  @override
  late final GeneratedColumn<String> branch = GeneratedColumn<String>(
      'branch', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _fileCountMeta =
      const VerificationMeta('fileCount');
  @override
  late final GeneratedColumn<int> fileCount = GeneratedColumn<int>(
      'file_count', aliasedName, false,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultValue: const Constant(0));
  static const VerificationMeta _bytesMeta = const VerificationMeta('bytes');
  @override
  late final GeneratedColumn<int> bytes = GeneratedColumn<int>(
      'bytes', aliasedName, false,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultValue: const Constant(0));
  static const VerificationMeta _checkedOutAtMeta =
      const VerificationMeta('checkedOutAt');
  @override
  late final GeneratedColumn<DateTime> checkedOutAt = GeneratedColumn<DateTime>(
      'checked_out_at', aliasedName, false,
      type: DriftSqlType.dateTime,
      requiredDuringInsert: false,
      clientDefault: DateTime.now);
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
      'status', aliasedName, false,
      type: DriftSqlType.string,
      requiredDuringInsert: false,
      defaultValue: const Constant('ready'));
  @override
  List<GeneratedColumn> get $columns => [
        accountId,
        repoKey,
        rootPath,
        branch,
        fileCount,
        bytes,
        checkedOutAt,
        status
      ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'offline_edit_repos';
  @override
  VerificationContext validateIntegrity(Insertable<OfflineEditRepo> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('repo_key')) {
      context.handle(_repoKeyMeta,
          repoKey.isAcceptableOrUnknown(data['repo_key']!, _repoKeyMeta));
    } else if (isInserting) {
      context.missing(_repoKeyMeta);
    }
    if (data.containsKey('root_path')) {
      context.handle(_rootPathMeta,
          rootPath.isAcceptableOrUnknown(data['root_path']!, _rootPathMeta));
    } else if (isInserting) {
      context.missing(_rootPathMeta);
    }
    if (data.containsKey('branch')) {
      context.handle(_branchMeta,
          branch.isAcceptableOrUnknown(data['branch']!, _branchMeta));
    }
    if (data.containsKey('file_count')) {
      context.handle(_fileCountMeta,
          fileCount.isAcceptableOrUnknown(data['file_count']!, _fileCountMeta));
    }
    if (data.containsKey('bytes')) {
      context.handle(
          _bytesMeta, bytes.isAcceptableOrUnknown(data['bytes']!, _bytesMeta));
    }
    if (data.containsKey('checked_out_at')) {
      context.handle(
          _checkedOutAtMeta,
          checkedOutAt.isAcceptableOrUnknown(
              data['checked_out_at']!, _checkedOutAtMeta));
    }
    if (data.containsKey('status')) {
      context.handle(_statusMeta,
          status.isAcceptableOrUnknown(data['status']!, _statusMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {accountId, repoKey};
  @override
  OfflineEditRepo map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return OfflineEditRepo(
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      repoKey: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}repo_key'])!,
      rootPath: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}root_path'])!,
      branch: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}branch']),
      fileCount: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}file_count'])!,
      bytes: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}bytes'])!,
      checkedOutAt: attachedDatabase.typeMapping.read(
          DriftSqlType.dateTime, data['${effectivePrefix}checked_out_at'])!,
      status: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}status'])!,
    );
  }

  @override
  $OfflineEditReposTable createAlias(String alias) {
    return $OfflineEditReposTable(attachedDatabase, alias);
  }
}

class OfflineEditRepo extends DataClass implements Insertable<OfflineEditRepo> {
  final String accountId;
  final String repoKey;
  final String rootPath;
  final String? branch;
  final int fileCount;
  final int bytes;
  final DateTime checkedOutAt;
  final String status;
  const OfflineEditRepo(
      {required this.accountId,
      required this.repoKey,
      required this.rootPath,
      this.branch,
      required this.fileCount,
      required this.bytes,
      required this.checkedOutAt,
      required this.status});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['account_id'] = Variable<String>(accountId);
    map['repo_key'] = Variable<String>(repoKey);
    map['root_path'] = Variable<String>(rootPath);
    if (!nullToAbsent || branch != null) {
      map['branch'] = Variable<String>(branch);
    }
    map['file_count'] = Variable<int>(fileCount);
    map['bytes'] = Variable<int>(bytes);
    map['checked_out_at'] = Variable<DateTime>(checkedOutAt);
    map['status'] = Variable<String>(status);
    return map;
  }

  OfflineEditReposCompanion toCompanion(bool nullToAbsent) {
    return OfflineEditReposCompanion(
      accountId: Value(accountId),
      repoKey: Value(repoKey),
      rootPath: Value(rootPath),
      branch:
          branch == null && nullToAbsent ? const Value.absent() : Value(branch),
      fileCount: Value(fileCount),
      bytes: Value(bytes),
      checkedOutAt: Value(checkedOutAt),
      status: Value(status),
    );
  }

  factory OfflineEditRepo.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return OfflineEditRepo(
      accountId: serializer.fromJson<String>(json['accountId']),
      repoKey: serializer.fromJson<String>(json['repoKey']),
      rootPath: serializer.fromJson<String>(json['rootPath']),
      branch: serializer.fromJson<String?>(json['branch']),
      fileCount: serializer.fromJson<int>(json['fileCount']),
      bytes: serializer.fromJson<int>(json['bytes']),
      checkedOutAt: serializer.fromJson<DateTime>(json['checkedOutAt']),
      status: serializer.fromJson<String>(json['status']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'accountId': serializer.toJson<String>(accountId),
      'repoKey': serializer.toJson<String>(repoKey),
      'rootPath': serializer.toJson<String>(rootPath),
      'branch': serializer.toJson<String?>(branch),
      'fileCount': serializer.toJson<int>(fileCount),
      'bytes': serializer.toJson<int>(bytes),
      'checkedOutAt': serializer.toJson<DateTime>(checkedOutAt),
      'status': serializer.toJson<String>(status),
    };
  }

  OfflineEditRepo copyWith(
          {String? accountId,
          String? repoKey,
          String? rootPath,
          Value<String?> branch = const Value.absent(),
          int? fileCount,
          int? bytes,
          DateTime? checkedOutAt,
          String? status}) =>
      OfflineEditRepo(
        accountId: accountId ?? this.accountId,
        repoKey: repoKey ?? this.repoKey,
        rootPath: rootPath ?? this.rootPath,
        branch: branch.present ? branch.value : this.branch,
        fileCount: fileCount ?? this.fileCount,
        bytes: bytes ?? this.bytes,
        checkedOutAt: checkedOutAt ?? this.checkedOutAt,
        status: status ?? this.status,
      );
  OfflineEditRepo copyWithCompanion(OfflineEditReposCompanion data) {
    return OfflineEditRepo(
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      repoKey: data.repoKey.present ? data.repoKey.value : this.repoKey,
      rootPath: data.rootPath.present ? data.rootPath.value : this.rootPath,
      branch: data.branch.present ? data.branch.value : this.branch,
      fileCount: data.fileCount.present ? data.fileCount.value : this.fileCount,
      bytes: data.bytes.present ? data.bytes.value : this.bytes,
      checkedOutAt: data.checkedOutAt.present
          ? data.checkedOutAt.value
          : this.checkedOutAt,
      status: data.status.present ? data.status.value : this.status,
    );
  }

  @override
  String toString() {
    return (StringBuffer('OfflineEditRepo(')
          ..write('accountId: $accountId, ')
          ..write('repoKey: $repoKey, ')
          ..write('rootPath: $rootPath, ')
          ..write('branch: $branch, ')
          ..write('fileCount: $fileCount, ')
          ..write('bytes: $bytes, ')
          ..write('checkedOutAt: $checkedOutAt, ')
          ..write('status: $status')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(accountId, repoKey, rootPath, branch,
      fileCount, bytes, checkedOutAt, status);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is OfflineEditRepo &&
          other.accountId == this.accountId &&
          other.repoKey == this.repoKey &&
          other.rootPath == this.rootPath &&
          other.branch == this.branch &&
          other.fileCount == this.fileCount &&
          other.bytes == this.bytes &&
          other.checkedOutAt == this.checkedOutAt &&
          other.status == this.status);
}

class OfflineEditReposCompanion extends UpdateCompanion<OfflineEditRepo> {
  final Value<String> accountId;
  final Value<String> repoKey;
  final Value<String> rootPath;
  final Value<String?> branch;
  final Value<int> fileCount;
  final Value<int> bytes;
  final Value<DateTime> checkedOutAt;
  final Value<String> status;
  final Value<int> rowid;
  const OfflineEditReposCompanion({
    this.accountId = const Value.absent(),
    this.repoKey = const Value.absent(),
    this.rootPath = const Value.absent(),
    this.branch = const Value.absent(),
    this.fileCount = const Value.absent(),
    this.bytes = const Value.absent(),
    this.checkedOutAt = const Value.absent(),
    this.status = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  OfflineEditReposCompanion.insert({
    required String accountId,
    required String repoKey,
    required String rootPath,
    this.branch = const Value.absent(),
    this.fileCount = const Value.absent(),
    this.bytes = const Value.absent(),
    this.checkedOutAt = const Value.absent(),
    this.status = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : accountId = Value(accountId),
        repoKey = Value(repoKey),
        rootPath = Value(rootPath);
  static Insertable<OfflineEditRepo> custom({
    Expression<String>? accountId,
    Expression<String>? repoKey,
    Expression<String>? rootPath,
    Expression<String>? branch,
    Expression<int>? fileCount,
    Expression<int>? bytes,
    Expression<DateTime>? checkedOutAt,
    Expression<String>? status,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (accountId != null) 'account_id': accountId,
      if (repoKey != null) 'repo_key': repoKey,
      if (rootPath != null) 'root_path': rootPath,
      if (branch != null) 'branch': branch,
      if (fileCount != null) 'file_count': fileCount,
      if (bytes != null) 'bytes': bytes,
      if (checkedOutAt != null) 'checked_out_at': checkedOutAt,
      if (status != null) 'status': status,
      if (rowid != null) 'rowid': rowid,
    });
  }

  OfflineEditReposCompanion copyWith(
      {Value<String>? accountId,
      Value<String>? repoKey,
      Value<String>? rootPath,
      Value<String?>? branch,
      Value<int>? fileCount,
      Value<int>? bytes,
      Value<DateTime>? checkedOutAt,
      Value<String>? status,
      Value<int>? rowid}) {
    return OfflineEditReposCompanion(
      accountId: accountId ?? this.accountId,
      repoKey: repoKey ?? this.repoKey,
      rootPath: rootPath ?? this.rootPath,
      branch: branch ?? this.branch,
      fileCount: fileCount ?? this.fileCount,
      bytes: bytes ?? this.bytes,
      checkedOutAt: checkedOutAt ?? this.checkedOutAt,
      status: status ?? this.status,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (repoKey.present) {
      map['repo_key'] = Variable<String>(repoKey.value);
    }
    if (rootPath.present) {
      map['root_path'] = Variable<String>(rootPath.value);
    }
    if (branch.present) {
      map['branch'] = Variable<String>(branch.value);
    }
    if (fileCount.present) {
      map['file_count'] = Variable<int>(fileCount.value);
    }
    if (bytes.present) {
      map['bytes'] = Variable<int>(bytes.value);
    }
    if (checkedOutAt.present) {
      map['checked_out_at'] = Variable<DateTime>(checkedOutAt.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('OfflineEditReposCompanion(')
          ..write('accountId: $accountId, ')
          ..write('repoKey: $repoKey, ')
          ..write('rootPath: $rootPath, ')
          ..write('branch: $branch, ')
          ..write('fileCount: $fileCount, ')
          ..write('bytes: $bytes, ')
          ..write('checkedOutAt: $checkedOutAt, ')
          ..write('status: $status, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $LocalConversationsTable extends LocalConversations
    with TableInfo<$LocalConversationsTable, LocalConversation> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalConversationsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
      'id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _repoKeyMeta =
      const VerificationMeta('repoKey');
  @override
  late final GeneratedColumn<String> repoKey = GeneratedColumn<String>(
      'repo_key', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
      'title', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _modelIdMeta =
      const VerificationMeta('modelId');
  @override
  late final GeneratedColumn<String> modelId = GeneratedColumn<String>(
      'model_id', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _createdAtMeta =
      const VerificationMeta('createdAt');
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
      'created_at', aliasedName, false,
      type: DriftSqlType.dateTime,
      requiredDuringInsert: false,
      clientDefault: DateTime.now);
  static const VerificationMeta _updatedAtMeta =
      const VerificationMeta('updatedAt');
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
      'updated_at', aliasedName, false,
      type: DriftSqlType.dateTime,
      requiredDuringInsert: false,
      clientDefault: DateTime.now);
  static const VerificationMeta _rawJsonMeta =
      const VerificationMeta('rawJson');
  @override
  late final GeneratedColumn<String> rawJson = GeneratedColumn<String>(
      'raw_json', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  @override
  List<GeneratedColumn> get $columns =>
      [accountId, id, repoKey, title, modelId, createdAt, updatedAt, rawJson];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_conversations';
  @override
  VerificationContext validateIntegrity(Insertable<LocalConversation> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('repo_key')) {
      context.handle(_repoKeyMeta,
          repoKey.isAcceptableOrUnknown(data['repo_key']!, _repoKeyMeta));
    }
    if (data.containsKey('title')) {
      context.handle(
          _titleMeta, title.isAcceptableOrUnknown(data['title']!, _titleMeta));
    }
    if (data.containsKey('model_id')) {
      context.handle(_modelIdMeta,
          modelId.isAcceptableOrUnknown(data['model_id']!, _modelIdMeta));
    }
    if (data.containsKey('created_at')) {
      context.handle(_createdAtMeta,
          createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta));
    }
    if (data.containsKey('updated_at')) {
      context.handle(_updatedAtMeta,
          updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta));
    }
    if (data.containsKey('raw_json')) {
      context.handle(_rawJsonMeta,
          rawJson.isAcceptableOrUnknown(data['raw_json']!, _rawJsonMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {accountId, id};
  @override
  LocalConversation map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalConversation(
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      id: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}id'])!,
      repoKey: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}repo_key']),
      title: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}title']),
      modelId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}model_id']),
      createdAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}created_at'])!,
      updatedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}updated_at'])!,
      rawJson: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}raw_json']),
    );
  }

  @override
  $LocalConversationsTable createAlias(String alias) {
    return $LocalConversationsTable(attachedDatabase, alias);
  }
}

class LocalConversation extends DataClass
    implements Insertable<LocalConversation> {
  final String accountId;
  final String id;
  final String? repoKey;
  final String? title;
  final String? modelId;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? rawJson;
  const LocalConversation(
      {required this.accountId,
      required this.id,
      this.repoKey,
      this.title,
      this.modelId,
      required this.createdAt,
      required this.updatedAt,
      this.rawJson});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['account_id'] = Variable<String>(accountId);
    map['id'] = Variable<String>(id);
    if (!nullToAbsent || repoKey != null) {
      map['repo_key'] = Variable<String>(repoKey);
    }
    if (!nullToAbsent || title != null) {
      map['title'] = Variable<String>(title);
    }
    if (!nullToAbsent || modelId != null) {
      map['model_id'] = Variable<String>(modelId);
    }
    map['created_at'] = Variable<DateTime>(createdAt);
    map['updated_at'] = Variable<DateTime>(updatedAt);
    if (!nullToAbsent || rawJson != null) {
      map['raw_json'] = Variable<String>(rawJson);
    }
    return map;
  }

  LocalConversationsCompanion toCompanion(bool nullToAbsent) {
    return LocalConversationsCompanion(
      accountId: Value(accountId),
      id: Value(id),
      repoKey: repoKey == null && nullToAbsent
          ? const Value.absent()
          : Value(repoKey),
      title:
          title == null && nullToAbsent ? const Value.absent() : Value(title),
      modelId: modelId == null && nullToAbsent
          ? const Value.absent()
          : Value(modelId),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      rawJson: rawJson == null && nullToAbsent
          ? const Value.absent()
          : Value(rawJson),
    );
  }

  factory LocalConversation.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalConversation(
      accountId: serializer.fromJson<String>(json['accountId']),
      id: serializer.fromJson<String>(json['id']),
      repoKey: serializer.fromJson<String?>(json['repoKey']),
      title: serializer.fromJson<String?>(json['title']),
      modelId: serializer.fromJson<String?>(json['modelId']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
      rawJson: serializer.fromJson<String?>(json['rawJson']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'accountId': serializer.toJson<String>(accountId),
      'id': serializer.toJson<String>(id),
      'repoKey': serializer.toJson<String?>(repoKey),
      'title': serializer.toJson<String?>(title),
      'modelId': serializer.toJson<String?>(modelId),
      'createdAt': serializer.toJson<DateTime>(createdAt),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
      'rawJson': serializer.toJson<String?>(rawJson),
    };
  }

  LocalConversation copyWith(
          {String? accountId,
          String? id,
          Value<String?> repoKey = const Value.absent(),
          Value<String?> title = const Value.absent(),
          Value<String?> modelId = const Value.absent(),
          DateTime? createdAt,
          DateTime? updatedAt,
          Value<String?> rawJson = const Value.absent()}) =>
      LocalConversation(
        accountId: accountId ?? this.accountId,
        id: id ?? this.id,
        repoKey: repoKey.present ? repoKey.value : this.repoKey,
        title: title.present ? title.value : this.title,
        modelId: modelId.present ? modelId.value : this.modelId,
        createdAt: createdAt ?? this.createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        rawJson: rawJson.present ? rawJson.value : this.rawJson,
      );
  LocalConversation copyWithCompanion(LocalConversationsCompanion data) {
    return LocalConversation(
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      id: data.id.present ? data.id.value : this.id,
      repoKey: data.repoKey.present ? data.repoKey.value : this.repoKey,
      title: data.title.present ? data.title.value : this.title,
      modelId: data.modelId.present ? data.modelId.value : this.modelId,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      rawJson: data.rawJson.present ? data.rawJson.value : this.rawJson,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalConversation(')
          ..write('accountId: $accountId, ')
          ..write('id: $id, ')
          ..write('repoKey: $repoKey, ')
          ..write('title: $title, ')
          ..write('modelId: $modelId, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rawJson: $rawJson')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
      accountId, id, repoKey, title, modelId, createdAt, updatedAt, rawJson);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalConversation &&
          other.accountId == this.accountId &&
          other.id == this.id &&
          other.repoKey == this.repoKey &&
          other.title == this.title &&
          other.modelId == this.modelId &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.rawJson == this.rawJson);
}

class LocalConversationsCompanion extends UpdateCompanion<LocalConversation> {
  final Value<String> accountId;
  final Value<String> id;
  final Value<String?> repoKey;
  final Value<String?> title;
  final Value<String?> modelId;
  final Value<DateTime> createdAt;
  final Value<DateTime> updatedAt;
  final Value<String?> rawJson;
  final Value<int> rowid;
  const LocalConversationsCompanion({
    this.accountId = const Value.absent(),
    this.id = const Value.absent(),
    this.repoKey = const Value.absent(),
    this.title = const Value.absent(),
    this.modelId = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rawJson = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  LocalConversationsCompanion.insert({
    required String accountId,
    required String id,
    this.repoKey = const Value.absent(),
    this.title = const Value.absent(),
    this.modelId = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rawJson = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : accountId = Value(accountId),
        id = Value(id);
  static Insertable<LocalConversation> custom({
    Expression<String>? accountId,
    Expression<String>? id,
    Expression<String>? repoKey,
    Expression<String>? title,
    Expression<String>? modelId,
    Expression<DateTime>? createdAt,
    Expression<DateTime>? updatedAt,
    Expression<String>? rawJson,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (accountId != null) 'account_id': accountId,
      if (id != null) 'id': id,
      if (repoKey != null) 'repo_key': repoKey,
      if (title != null) 'title': title,
      if (modelId != null) 'model_id': modelId,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rawJson != null) 'raw_json': rawJson,
      if (rowid != null) 'rowid': rowid,
    });
  }

  LocalConversationsCompanion copyWith(
      {Value<String>? accountId,
      Value<String>? id,
      Value<String?>? repoKey,
      Value<String?>? title,
      Value<String?>? modelId,
      Value<DateTime>? createdAt,
      Value<DateTime>? updatedAt,
      Value<String?>? rawJson,
      Value<int>? rowid}) {
    return LocalConversationsCompanion(
      accountId: accountId ?? this.accountId,
      id: id ?? this.id,
      repoKey: repoKey ?? this.repoKey,
      title: title ?? this.title,
      modelId: modelId ?? this.modelId,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      rawJson: rawJson ?? this.rawJson,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (repoKey.present) {
      map['repo_key'] = Variable<String>(repoKey.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (modelId.present) {
      map['model_id'] = Variable<String>(modelId.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (rawJson.present) {
      map['raw_json'] = Variable<String>(rawJson.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalConversationsCompanion(')
          ..write('accountId: $accountId, ')
          ..write('id: $id, ')
          ..write('repoKey: $repoKey, ')
          ..write('title: $title, ')
          ..write('modelId: $modelId, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rawJson: $rawJson, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $LocalEventsTable extends LocalEvents
    with TableInfo<$LocalEventsTable, LocalEvent> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LocalEventsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _conversationIdMeta =
      const VerificationMeta('conversationId');
  @override
  late final GeneratedColumn<String> conversationId = GeneratedColumn<String>(
      'conversation_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _eventIdMeta =
      const VerificationMeta('eventId');
  @override
  late final GeneratedColumn<String> eventId = GeneratedColumn<String>(
      'event_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _seqMeta = const VerificationMeta('seq');
  @override
  late final GeneratedColumn<int> seq = GeneratedColumn<int>(
      'seq', aliasedName, false,
      type: DriftSqlType.int, requiredDuringInsert: true);
  static const VerificationMeta _roleMeta = const VerificationMeta('role');
  @override
  late final GeneratedColumn<String> role = GeneratedColumn<String>(
      'role', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _contentMeta =
      const VerificationMeta('content');
  @override
  late final GeneratedColumn<String> content = GeneratedColumn<String>(
      'content', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _createdAtMeta =
      const VerificationMeta('createdAt');
  @override
  late final GeneratedColumn<DateTime> createdAt = GeneratedColumn<DateTime>(
      'created_at', aliasedName, false,
      type: DriftSqlType.dateTime,
      requiredDuringInsert: false,
      clientDefault: DateTime.now);
  @override
  List<GeneratedColumn> get $columns =>
      [accountId, conversationId, eventId, seq, role, content, createdAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'local_events';
  @override
  VerificationContext validateIntegrity(Insertable<LocalEvent> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('conversation_id')) {
      context.handle(
          _conversationIdMeta,
          conversationId.isAcceptableOrUnknown(
              data['conversation_id']!, _conversationIdMeta));
    } else if (isInserting) {
      context.missing(_conversationIdMeta);
    }
    if (data.containsKey('event_id')) {
      context.handle(_eventIdMeta,
          eventId.isAcceptableOrUnknown(data['event_id']!, _eventIdMeta));
    } else if (isInserting) {
      context.missing(_eventIdMeta);
    }
    if (data.containsKey('seq')) {
      context.handle(
          _seqMeta, seq.isAcceptableOrUnknown(data['seq']!, _seqMeta));
    } else if (isInserting) {
      context.missing(_seqMeta);
    }
    if (data.containsKey('role')) {
      context.handle(
          _roleMeta, role.isAcceptableOrUnknown(data['role']!, _roleMeta));
    } else if (isInserting) {
      context.missing(_roleMeta);
    }
    if (data.containsKey('content')) {
      context.handle(_contentMeta,
          content.isAcceptableOrUnknown(data['content']!, _contentMeta));
    } else if (isInserting) {
      context.missing(_contentMeta);
    }
    if (data.containsKey('created_at')) {
      context.handle(_createdAtMeta,
          createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {accountId, conversationId, eventId};
  @override
  LocalEvent map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LocalEvent(
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      conversationId: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}conversation_id'])!,
      eventId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}event_id'])!,
      seq: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}seq'])!,
      role: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}role'])!,
      content: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}content'])!,
      createdAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}created_at'])!,
    );
  }

  @override
  $LocalEventsTable createAlias(String alias) {
    return $LocalEventsTable(attachedDatabase, alias);
  }
}

class LocalEvent extends DataClass implements Insertable<LocalEvent> {
  final String accountId;
  final String conversationId;
  final String eventId;
  final int seq;
  final String role;
  final String content;
  final DateTime createdAt;
  const LocalEvent(
      {required this.accountId,
      required this.conversationId,
      required this.eventId,
      required this.seq,
      required this.role,
      required this.content,
      required this.createdAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['account_id'] = Variable<String>(accountId);
    map['conversation_id'] = Variable<String>(conversationId);
    map['event_id'] = Variable<String>(eventId);
    map['seq'] = Variable<int>(seq);
    map['role'] = Variable<String>(role);
    map['content'] = Variable<String>(content);
    map['created_at'] = Variable<DateTime>(createdAt);
    return map;
  }

  LocalEventsCompanion toCompanion(bool nullToAbsent) {
    return LocalEventsCompanion(
      accountId: Value(accountId),
      conversationId: Value(conversationId),
      eventId: Value(eventId),
      seq: Value(seq),
      role: Value(role),
      content: Value(content),
      createdAt: Value(createdAt),
    );
  }

  factory LocalEvent.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LocalEvent(
      accountId: serializer.fromJson<String>(json['accountId']),
      conversationId: serializer.fromJson<String>(json['conversationId']),
      eventId: serializer.fromJson<String>(json['eventId']),
      seq: serializer.fromJson<int>(json['seq']),
      role: serializer.fromJson<String>(json['role']),
      content: serializer.fromJson<String>(json['content']),
      createdAt: serializer.fromJson<DateTime>(json['createdAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'accountId': serializer.toJson<String>(accountId),
      'conversationId': serializer.toJson<String>(conversationId),
      'eventId': serializer.toJson<String>(eventId),
      'seq': serializer.toJson<int>(seq),
      'role': serializer.toJson<String>(role),
      'content': serializer.toJson<String>(content),
      'createdAt': serializer.toJson<DateTime>(createdAt),
    };
  }

  LocalEvent copyWith(
          {String? accountId,
          String? conversationId,
          String? eventId,
          int? seq,
          String? role,
          String? content,
          DateTime? createdAt}) =>
      LocalEvent(
        accountId: accountId ?? this.accountId,
        conversationId: conversationId ?? this.conversationId,
        eventId: eventId ?? this.eventId,
        seq: seq ?? this.seq,
        role: role ?? this.role,
        content: content ?? this.content,
        createdAt: createdAt ?? this.createdAt,
      );
  LocalEvent copyWithCompanion(LocalEventsCompanion data) {
    return LocalEvent(
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      conversationId: data.conversationId.present
          ? data.conversationId.value
          : this.conversationId,
      eventId: data.eventId.present ? data.eventId.value : this.eventId,
      seq: data.seq.present ? data.seq.value : this.seq,
      role: data.role.present ? data.role.value : this.role,
      content: data.content.present ? data.content.value : this.content,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LocalEvent(')
          ..write('accountId: $accountId, ')
          ..write('conversationId: $conversationId, ')
          ..write('eventId: $eventId, ')
          ..write('seq: $seq, ')
          ..write('role: $role, ')
          ..write('content: $content, ')
          ..write('createdAt: $createdAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
      accountId, conversationId, eventId, seq, role, content, createdAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocalEvent &&
          other.accountId == this.accountId &&
          other.conversationId == this.conversationId &&
          other.eventId == this.eventId &&
          other.seq == this.seq &&
          other.role == this.role &&
          other.content == this.content &&
          other.createdAt == this.createdAt);
}

class LocalEventsCompanion extends UpdateCompanion<LocalEvent> {
  final Value<String> accountId;
  final Value<String> conversationId;
  final Value<String> eventId;
  final Value<int> seq;
  final Value<String> role;
  final Value<String> content;
  final Value<DateTime> createdAt;
  final Value<int> rowid;
  const LocalEventsCompanion({
    this.accountId = const Value.absent(),
    this.conversationId = const Value.absent(),
    this.eventId = const Value.absent(),
    this.seq = const Value.absent(),
    this.role = const Value.absent(),
    this.content = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  LocalEventsCompanion.insert({
    required String accountId,
    required String conversationId,
    required String eventId,
    required int seq,
    required String role,
    required String content,
    this.createdAt = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : accountId = Value(accountId),
        conversationId = Value(conversationId),
        eventId = Value(eventId),
        seq = Value(seq),
        role = Value(role),
        content = Value(content);
  static Insertable<LocalEvent> custom({
    Expression<String>? accountId,
    Expression<String>? conversationId,
    Expression<String>? eventId,
    Expression<int>? seq,
    Expression<String>? role,
    Expression<String>? content,
    Expression<DateTime>? createdAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (accountId != null) 'account_id': accountId,
      if (conversationId != null) 'conversation_id': conversationId,
      if (eventId != null) 'event_id': eventId,
      if (seq != null) 'seq': seq,
      if (role != null) 'role': role,
      if (content != null) 'content': content,
      if (createdAt != null) 'created_at': createdAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  LocalEventsCompanion copyWith(
      {Value<String>? accountId,
      Value<String>? conversationId,
      Value<String>? eventId,
      Value<int>? seq,
      Value<String>? role,
      Value<String>? content,
      Value<DateTime>? createdAt,
      Value<int>? rowid}) {
    return LocalEventsCompanion(
      accountId: accountId ?? this.accountId,
      conversationId: conversationId ?? this.conversationId,
      eventId: eventId ?? this.eventId,
      seq: seq ?? this.seq,
      role: role ?? this.role,
      content: content ?? this.content,
      createdAt: createdAt ?? this.createdAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (conversationId.present) {
      map['conversation_id'] = Variable<String>(conversationId.value);
    }
    if (eventId.present) {
      map['event_id'] = Variable<String>(eventId.value);
    }
    if (seq.present) {
      map['seq'] = Variable<int>(seq.value);
    }
    if (role.present) {
      map['role'] = Variable<String>(role.value);
    }
    if (content.present) {
      map['content'] = Variable<String>(content.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<DateTime>(createdAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LocalEventsCompanion(')
          ..write('accountId: $accountId, ')
          ..write('conversationId: $conversationId, ')
          ..write('eventId: $eventId, ')
          ..write('seq: $seq, ')
          ..write('role: $role, ')
          ..write('content: $content, ')
          ..write('createdAt: $createdAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $IdeChatCacheTable extends IdeChatCache
    with TableInfo<$IdeChatCacheTable, IdeChatCacheData> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $IdeChatCacheTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
      'id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
      'title', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _repoKeyMeta =
      const VerificationMeta('repoKey');
  @override
  late final GeneratedColumn<String> repoKey = GeneratedColumn<String>(
      'repo_key', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _transcriptJsonMeta =
      const VerificationMeta('transcriptJson');
  @override
  late final GeneratedColumn<String> transcriptJson = GeneratedColumn<String>(
      'transcript_json', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _updatedAtMeta =
      const VerificationMeta('updatedAt');
  @override
  late final GeneratedColumn<DateTime> updatedAt = GeneratedColumn<DateTime>(
      'updated_at', aliasedName, false,
      type: DriftSqlType.dateTime, requiredDuringInsert: true);
  static const VerificationMeta _cachedAtMeta =
      const VerificationMeta('cachedAt');
  @override
  late final GeneratedColumn<DateTime> cachedAt = GeneratedColumn<DateTime>(
      'cached_at', aliasedName, false,
      type: DriftSqlType.dateTime, requiredDuringInsert: true);
  @override
  List<GeneratedColumn> get $columns =>
      [id, accountId, title, repoKey, transcriptJson, updatedAt, cachedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'ide_chat_cache';
  @override
  VerificationContext validateIntegrity(Insertable<IdeChatCacheData> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('title')) {
      context.handle(
          _titleMeta, title.isAcceptableOrUnknown(data['title']!, _titleMeta));
    }
    if (data.containsKey('repo_key')) {
      context.handle(_repoKeyMeta,
          repoKey.isAcceptableOrUnknown(data['repo_key']!, _repoKeyMeta));
    }
    if (data.containsKey('transcript_json')) {
      context.handle(
          _transcriptJsonMeta,
          transcriptJson.isAcceptableOrUnknown(
              data['transcript_json']!, _transcriptJsonMeta));
    } else if (isInserting) {
      context.missing(_transcriptJsonMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(_updatedAtMeta,
          updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta));
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('cached_at')) {
      context.handle(_cachedAtMeta,
          cachedAt.isAcceptableOrUnknown(data['cached_at']!, _cachedAtMeta));
    } else if (isInserting) {
      context.missing(_cachedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id, accountId};
  @override
  IdeChatCacheData map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return IdeChatCacheData(
      id: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}id'])!,
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      title: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}title']),
      repoKey: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}repo_key']),
      transcriptJson: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}transcript_json'])!,
      updatedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}updated_at'])!,
      cachedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}cached_at'])!,
    );
  }

  @override
  $IdeChatCacheTable createAlias(String alias) {
    return $IdeChatCacheTable(attachedDatabase, alias);
  }
}

class IdeChatCacheData extends DataClass
    implements Insertable<IdeChatCacheData> {
  final String id;
  final String accountId;
  final String? title;
  final String? repoKey;
  final String transcriptJson;
  final DateTime updatedAt;
  final DateTime cachedAt;
  const IdeChatCacheData(
      {required this.id,
      required this.accountId,
      this.title,
      this.repoKey,
      required this.transcriptJson,
      required this.updatedAt,
      required this.cachedAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['account_id'] = Variable<String>(accountId);
    if (!nullToAbsent || title != null) {
      map['title'] = Variable<String>(title);
    }
    if (!nullToAbsent || repoKey != null) {
      map['repo_key'] = Variable<String>(repoKey);
    }
    map['transcript_json'] = Variable<String>(transcriptJson);
    map['updated_at'] = Variable<DateTime>(updatedAt);
    map['cached_at'] = Variable<DateTime>(cachedAt);
    return map;
  }

  IdeChatCacheCompanion toCompanion(bool nullToAbsent) {
    return IdeChatCacheCompanion(
      id: Value(id),
      accountId: Value(accountId),
      title:
          title == null && nullToAbsent ? const Value.absent() : Value(title),
      repoKey: repoKey == null && nullToAbsent
          ? const Value.absent()
          : Value(repoKey),
      transcriptJson: Value(transcriptJson),
      updatedAt: Value(updatedAt),
      cachedAt: Value(cachedAt),
    );
  }

  factory IdeChatCacheData.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return IdeChatCacheData(
      id: serializer.fromJson<String>(json['id']),
      accountId: serializer.fromJson<String>(json['accountId']),
      title: serializer.fromJson<String?>(json['title']),
      repoKey: serializer.fromJson<String?>(json['repoKey']),
      transcriptJson: serializer.fromJson<String>(json['transcriptJson']),
      updatedAt: serializer.fromJson<DateTime>(json['updatedAt']),
      cachedAt: serializer.fromJson<DateTime>(json['cachedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'accountId': serializer.toJson<String>(accountId),
      'title': serializer.toJson<String?>(title),
      'repoKey': serializer.toJson<String?>(repoKey),
      'transcriptJson': serializer.toJson<String>(transcriptJson),
      'updatedAt': serializer.toJson<DateTime>(updatedAt),
      'cachedAt': serializer.toJson<DateTime>(cachedAt),
    };
  }

  IdeChatCacheData copyWith(
          {String? id,
          String? accountId,
          Value<String?> title = const Value.absent(),
          Value<String?> repoKey = const Value.absent(),
          String? transcriptJson,
          DateTime? updatedAt,
          DateTime? cachedAt}) =>
      IdeChatCacheData(
        id: id ?? this.id,
        accountId: accountId ?? this.accountId,
        title: title.present ? title.value : this.title,
        repoKey: repoKey.present ? repoKey.value : this.repoKey,
        transcriptJson: transcriptJson ?? this.transcriptJson,
        updatedAt: updatedAt ?? this.updatedAt,
        cachedAt: cachedAt ?? this.cachedAt,
      );
  IdeChatCacheData copyWithCompanion(IdeChatCacheCompanion data) {
    return IdeChatCacheData(
      id: data.id.present ? data.id.value : this.id,
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      title: data.title.present ? data.title.value : this.title,
      repoKey: data.repoKey.present ? data.repoKey.value : this.repoKey,
      transcriptJson: data.transcriptJson.present
          ? data.transcriptJson.value
          : this.transcriptJson,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      cachedAt: data.cachedAt.present ? data.cachedAt.value : this.cachedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('IdeChatCacheData(')
          ..write('id: $id, ')
          ..write('accountId: $accountId, ')
          ..write('title: $title, ')
          ..write('repoKey: $repoKey, ')
          ..write('transcriptJson: $transcriptJson, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('cachedAt: $cachedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
      id, accountId, title, repoKey, transcriptJson, updatedAt, cachedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is IdeChatCacheData &&
          other.id == this.id &&
          other.accountId == this.accountId &&
          other.title == this.title &&
          other.repoKey == this.repoKey &&
          other.transcriptJson == this.transcriptJson &&
          other.updatedAt == this.updatedAt &&
          other.cachedAt == this.cachedAt);
}

class IdeChatCacheCompanion extends UpdateCompanion<IdeChatCacheData> {
  final Value<String> id;
  final Value<String> accountId;
  final Value<String?> title;
  final Value<String?> repoKey;
  final Value<String> transcriptJson;
  final Value<DateTime> updatedAt;
  final Value<DateTime> cachedAt;
  final Value<int> rowid;
  const IdeChatCacheCompanion({
    this.id = const Value.absent(),
    this.accountId = const Value.absent(),
    this.title = const Value.absent(),
    this.repoKey = const Value.absent(),
    this.transcriptJson = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.cachedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  IdeChatCacheCompanion.insert({
    required String id,
    required String accountId,
    this.title = const Value.absent(),
    this.repoKey = const Value.absent(),
    required String transcriptJson,
    required DateTime updatedAt,
    required DateTime cachedAt,
    this.rowid = const Value.absent(),
  })  : id = Value(id),
        accountId = Value(accountId),
        transcriptJson = Value(transcriptJson),
        updatedAt = Value(updatedAt),
        cachedAt = Value(cachedAt);
  static Insertable<IdeChatCacheData> custom({
    Expression<String>? id,
    Expression<String>? accountId,
    Expression<String>? title,
    Expression<String>? repoKey,
    Expression<String>? transcriptJson,
    Expression<DateTime>? updatedAt,
    Expression<DateTime>? cachedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (accountId != null) 'account_id': accountId,
      if (title != null) 'title': title,
      if (repoKey != null) 'repo_key': repoKey,
      if (transcriptJson != null) 'transcript_json': transcriptJson,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (cachedAt != null) 'cached_at': cachedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  IdeChatCacheCompanion copyWith(
      {Value<String>? id,
      Value<String>? accountId,
      Value<String?>? title,
      Value<String?>? repoKey,
      Value<String>? transcriptJson,
      Value<DateTime>? updatedAt,
      Value<DateTime>? cachedAt,
      Value<int>? rowid}) {
    return IdeChatCacheCompanion(
      id: id ?? this.id,
      accountId: accountId ?? this.accountId,
      title: title ?? this.title,
      repoKey: repoKey ?? this.repoKey,
      transcriptJson: transcriptJson ?? this.transcriptJson,
      updatedAt: updatedAt ?? this.updatedAt,
      cachedAt: cachedAt ?? this.cachedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (repoKey.present) {
      map['repo_key'] = Variable<String>(repoKey.value);
    }
    if (transcriptJson.present) {
      map['transcript_json'] = Variable<String>(transcriptJson.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<DateTime>(updatedAt.value);
    }
    if (cachedAt.present) {
      map['cached_at'] = Variable<DateTime>(cachedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('IdeChatCacheCompanion(')
          ..write('id: $id, ')
          ..write('accountId: $accountId, ')
          ..write('title: $title, ')
          ..write('repoKey: $repoKey, ')
          ..write('transcriptJson: $transcriptJson, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('cachedAt: $cachedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $InstalledTargetsTable extends InstalledTargets
    with TableInfo<$InstalledTargetsTable, InstalledTarget> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $InstalledTargetsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _repoFullNameMeta =
      const VerificationMeta('repoFullName');
  @override
  late final GeneratedColumn<String> repoFullName = GeneratedColumn<String>(
      'repo_full_name', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _targetMeta = const VerificationMeta('target');
  @override
  late final GeneratedColumn<String> target = GeneratedColumn<String>(
      'target', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _slugMeta = const VerificationMeta('slug');
  @override
  late final GeneratedColumn<String> slug = GeneratedColumn<String>(
      'slug', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _urlMeta = const VerificationMeta('url');
  @override
  late final GeneratedColumn<String> url = GeneratedColumn<String>(
      'url', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _packageIdMeta =
      const VerificationMeta('packageId');
  @override
  late final GeneratedColumn<String> packageId = GeneratedColumn<String>(
      'package_id', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _lastDeployedAtMeta =
      const VerificationMeta('lastDeployedAt');
  @override
  late final GeneratedColumn<DateTime> lastDeployedAt =
      GeneratedColumn<DateTime>('last_deployed_at', aliasedName, true,
          type: DriftSqlType.dateTime, requiredDuringInsert: false);
  static const VerificationMeta _expiresAtMeta =
      const VerificationMeta('expiresAt');
  @override
  late final GeneratedColumn<DateTime> expiresAt = GeneratedColumn<DateTime>(
      'expires_at', aliasedName, true,
      type: DriftSqlType.dateTime, requiredDuringInsert: false);
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
      'status', aliasedName, false,
      type: DriftSqlType.string,
      requiredDuringInsert: false,
      defaultValue: const Constant('live'));
  @override
  List<GeneratedColumn> get $columns => [
        accountId,
        repoFullName,
        target,
        slug,
        url,
        packageId,
        lastDeployedAt,
        expiresAt,
        status
      ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'installed_targets';
  @override
  VerificationContext validateIntegrity(Insertable<InstalledTarget> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('repo_full_name')) {
      context.handle(
          _repoFullNameMeta,
          repoFullName.isAcceptableOrUnknown(
              data['repo_full_name']!, _repoFullNameMeta));
    } else if (isInserting) {
      context.missing(_repoFullNameMeta);
    }
    if (data.containsKey('target')) {
      context.handle(_targetMeta,
          target.isAcceptableOrUnknown(data['target']!, _targetMeta));
    } else if (isInserting) {
      context.missing(_targetMeta);
    }
    if (data.containsKey('slug')) {
      context.handle(
          _slugMeta, slug.isAcceptableOrUnknown(data['slug']!, _slugMeta));
    }
    if (data.containsKey('url')) {
      context.handle(
          _urlMeta, url.isAcceptableOrUnknown(data['url']!, _urlMeta));
    }
    if (data.containsKey('package_id')) {
      context.handle(_packageIdMeta,
          packageId.isAcceptableOrUnknown(data['package_id']!, _packageIdMeta));
    }
    if (data.containsKey('last_deployed_at')) {
      context.handle(
          _lastDeployedAtMeta,
          lastDeployedAt.isAcceptableOrUnknown(
              data['last_deployed_at']!, _lastDeployedAtMeta));
    }
    if (data.containsKey('expires_at')) {
      context.handle(_expiresAtMeta,
          expiresAt.isAcceptableOrUnknown(data['expires_at']!, _expiresAtMeta));
    }
    if (data.containsKey('status')) {
      context.handle(_statusMeta,
          status.isAcceptableOrUnknown(data['status']!, _statusMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {accountId, repoFullName, target};
  @override
  InstalledTarget map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return InstalledTarget(
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      repoFullName: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}repo_full_name'])!,
      target: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}target'])!,
      slug: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}slug']),
      url: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}url']),
      packageId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}package_id']),
      lastDeployedAt: attachedDatabase.typeMapping.read(
          DriftSqlType.dateTime, data['${effectivePrefix}last_deployed_at']),
      expiresAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}expires_at']),
      status: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}status'])!,
    );
  }

  @override
  $InstalledTargetsTable createAlias(String alias) {
    return $InstalledTargetsTable(attachedDatabase, alias);
  }
}

class InstalledTarget extends DataClass implements Insertable<InstalledTarget> {
  final String accountId;
  final String repoFullName;
  final String target;
  final String? slug;
  final String? url;
  final String? packageId;
  final DateTime? lastDeployedAt;
  final DateTime? expiresAt;
  final String status;
  const InstalledTarget(
      {required this.accountId,
      required this.repoFullName,
      required this.target,
      this.slug,
      this.url,
      this.packageId,
      this.lastDeployedAt,
      this.expiresAt,
      required this.status});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['account_id'] = Variable<String>(accountId);
    map['repo_full_name'] = Variable<String>(repoFullName);
    map['target'] = Variable<String>(target);
    if (!nullToAbsent || slug != null) {
      map['slug'] = Variable<String>(slug);
    }
    if (!nullToAbsent || url != null) {
      map['url'] = Variable<String>(url);
    }
    if (!nullToAbsent || packageId != null) {
      map['package_id'] = Variable<String>(packageId);
    }
    if (!nullToAbsent || lastDeployedAt != null) {
      map['last_deployed_at'] = Variable<DateTime>(lastDeployedAt);
    }
    if (!nullToAbsent || expiresAt != null) {
      map['expires_at'] = Variable<DateTime>(expiresAt);
    }
    map['status'] = Variable<String>(status);
    return map;
  }

  InstalledTargetsCompanion toCompanion(bool nullToAbsent) {
    return InstalledTargetsCompanion(
      accountId: Value(accountId),
      repoFullName: Value(repoFullName),
      target: Value(target),
      slug: slug == null && nullToAbsent ? const Value.absent() : Value(slug),
      url: url == null && nullToAbsent ? const Value.absent() : Value(url),
      packageId: packageId == null && nullToAbsent
          ? const Value.absent()
          : Value(packageId),
      lastDeployedAt: lastDeployedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(lastDeployedAt),
      expiresAt: expiresAt == null && nullToAbsent
          ? const Value.absent()
          : Value(expiresAt),
      status: Value(status),
    );
  }

  factory InstalledTarget.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return InstalledTarget(
      accountId: serializer.fromJson<String>(json['accountId']),
      repoFullName: serializer.fromJson<String>(json['repoFullName']),
      target: serializer.fromJson<String>(json['target']),
      slug: serializer.fromJson<String?>(json['slug']),
      url: serializer.fromJson<String?>(json['url']),
      packageId: serializer.fromJson<String?>(json['packageId']),
      lastDeployedAt: serializer.fromJson<DateTime?>(json['lastDeployedAt']),
      expiresAt: serializer.fromJson<DateTime?>(json['expiresAt']),
      status: serializer.fromJson<String>(json['status']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'accountId': serializer.toJson<String>(accountId),
      'repoFullName': serializer.toJson<String>(repoFullName),
      'target': serializer.toJson<String>(target),
      'slug': serializer.toJson<String?>(slug),
      'url': serializer.toJson<String?>(url),
      'packageId': serializer.toJson<String?>(packageId),
      'lastDeployedAt': serializer.toJson<DateTime?>(lastDeployedAt),
      'expiresAt': serializer.toJson<DateTime?>(expiresAt),
      'status': serializer.toJson<String>(status),
    };
  }

  InstalledTarget copyWith(
          {String? accountId,
          String? repoFullName,
          String? target,
          Value<String?> slug = const Value.absent(),
          Value<String?> url = const Value.absent(),
          Value<String?> packageId = const Value.absent(),
          Value<DateTime?> lastDeployedAt = const Value.absent(),
          Value<DateTime?> expiresAt = const Value.absent(),
          String? status}) =>
      InstalledTarget(
        accountId: accountId ?? this.accountId,
        repoFullName: repoFullName ?? this.repoFullName,
        target: target ?? this.target,
        slug: slug.present ? slug.value : this.slug,
        url: url.present ? url.value : this.url,
        packageId: packageId.present ? packageId.value : this.packageId,
        lastDeployedAt:
            lastDeployedAt.present ? lastDeployedAt.value : this.lastDeployedAt,
        expiresAt: expiresAt.present ? expiresAt.value : this.expiresAt,
        status: status ?? this.status,
      );
  InstalledTarget copyWithCompanion(InstalledTargetsCompanion data) {
    return InstalledTarget(
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      repoFullName: data.repoFullName.present
          ? data.repoFullName.value
          : this.repoFullName,
      target: data.target.present ? data.target.value : this.target,
      slug: data.slug.present ? data.slug.value : this.slug,
      url: data.url.present ? data.url.value : this.url,
      packageId: data.packageId.present ? data.packageId.value : this.packageId,
      lastDeployedAt: data.lastDeployedAt.present
          ? data.lastDeployedAt.value
          : this.lastDeployedAt,
      expiresAt: data.expiresAt.present ? data.expiresAt.value : this.expiresAt,
      status: data.status.present ? data.status.value : this.status,
    );
  }

  @override
  String toString() {
    return (StringBuffer('InstalledTarget(')
          ..write('accountId: $accountId, ')
          ..write('repoFullName: $repoFullName, ')
          ..write('target: $target, ')
          ..write('slug: $slug, ')
          ..write('url: $url, ')
          ..write('packageId: $packageId, ')
          ..write('lastDeployedAt: $lastDeployedAt, ')
          ..write('expiresAt: $expiresAt, ')
          ..write('status: $status')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(accountId, repoFullName, target, slug, url,
      packageId, lastDeployedAt, expiresAt, status);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is InstalledTarget &&
          other.accountId == this.accountId &&
          other.repoFullName == this.repoFullName &&
          other.target == this.target &&
          other.slug == this.slug &&
          other.url == this.url &&
          other.packageId == this.packageId &&
          other.lastDeployedAt == this.lastDeployedAt &&
          other.expiresAt == this.expiresAt &&
          other.status == this.status);
}

class InstalledTargetsCompanion extends UpdateCompanion<InstalledTarget> {
  final Value<String> accountId;
  final Value<String> repoFullName;
  final Value<String> target;
  final Value<String?> slug;
  final Value<String?> url;
  final Value<String?> packageId;
  final Value<DateTime?> lastDeployedAt;
  final Value<DateTime?> expiresAt;
  final Value<String> status;
  final Value<int> rowid;
  const InstalledTargetsCompanion({
    this.accountId = const Value.absent(),
    this.repoFullName = const Value.absent(),
    this.target = const Value.absent(),
    this.slug = const Value.absent(),
    this.url = const Value.absent(),
    this.packageId = const Value.absent(),
    this.lastDeployedAt = const Value.absent(),
    this.expiresAt = const Value.absent(),
    this.status = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  InstalledTargetsCompanion.insert({
    required String accountId,
    required String repoFullName,
    required String target,
    this.slug = const Value.absent(),
    this.url = const Value.absent(),
    this.packageId = const Value.absent(),
    this.lastDeployedAt = const Value.absent(),
    this.expiresAt = const Value.absent(),
    this.status = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : accountId = Value(accountId),
        repoFullName = Value(repoFullName),
        target = Value(target);
  static Insertable<InstalledTarget> custom({
    Expression<String>? accountId,
    Expression<String>? repoFullName,
    Expression<String>? target,
    Expression<String>? slug,
    Expression<String>? url,
    Expression<String>? packageId,
    Expression<DateTime>? lastDeployedAt,
    Expression<DateTime>? expiresAt,
    Expression<String>? status,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (accountId != null) 'account_id': accountId,
      if (repoFullName != null) 'repo_full_name': repoFullName,
      if (target != null) 'target': target,
      if (slug != null) 'slug': slug,
      if (url != null) 'url': url,
      if (packageId != null) 'package_id': packageId,
      if (lastDeployedAt != null) 'last_deployed_at': lastDeployedAt,
      if (expiresAt != null) 'expires_at': expiresAt,
      if (status != null) 'status': status,
      if (rowid != null) 'rowid': rowid,
    });
  }

  InstalledTargetsCompanion copyWith(
      {Value<String>? accountId,
      Value<String>? repoFullName,
      Value<String>? target,
      Value<String?>? slug,
      Value<String?>? url,
      Value<String?>? packageId,
      Value<DateTime?>? lastDeployedAt,
      Value<DateTime?>? expiresAt,
      Value<String>? status,
      Value<int>? rowid}) {
    return InstalledTargetsCompanion(
      accountId: accountId ?? this.accountId,
      repoFullName: repoFullName ?? this.repoFullName,
      target: target ?? this.target,
      slug: slug ?? this.slug,
      url: url ?? this.url,
      packageId: packageId ?? this.packageId,
      lastDeployedAt: lastDeployedAt ?? this.lastDeployedAt,
      expiresAt: expiresAt ?? this.expiresAt,
      status: status ?? this.status,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (repoFullName.present) {
      map['repo_full_name'] = Variable<String>(repoFullName.value);
    }
    if (target.present) {
      map['target'] = Variable<String>(target.value);
    }
    if (slug.present) {
      map['slug'] = Variable<String>(slug.value);
    }
    if (url.present) {
      map['url'] = Variable<String>(url.value);
    }
    if (packageId.present) {
      map['package_id'] = Variable<String>(packageId.value);
    }
    if (lastDeployedAt.present) {
      map['last_deployed_at'] = Variable<DateTime>(lastDeployedAt.value);
    }
    if (expiresAt.present) {
      map['expires_at'] = Variable<DateTime>(expiresAt.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('InstalledTargetsCompanion(')
          ..write('accountId: $accountId, ')
          ..write('repoFullName: $repoFullName, ')
          ..write('target: $target, ')
          ..write('slug: $slug, ')
          ..write('url: $url, ')
          ..write('packageId: $packageId, ')
          ..write('lastDeployedAt: $lastDeployedAt, ')
          ..write('expiresAt: $expiresAt, ')
          ..write('status: $status, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $BackgroundJobsTable extends BackgroundJobs
    with TableInfo<$BackgroundJobsTable, BackgroundJob> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $BackgroundJobsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _accountIdMeta =
      const VerificationMeta('accountId');
  @override
  late final GeneratedColumn<String> accountId = GeneratedColumn<String>(
      'account_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _jobIdMeta = const VerificationMeta('jobId');
  @override
  late final GeneratedColumn<String> jobId = GeneratedColumn<String>(
      'job_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _kindMeta = const VerificationMeta('kind');
  @override
  late final GeneratedColumn<String> kind = GeneratedColumn<String>(
      'kind', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _repoFullNameMeta =
      const VerificationMeta('repoFullName');
  @override
  late final GeneratedColumn<String> repoFullName = GeneratedColumn<String>(
      'repo_full_name', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _gitProviderMeta =
      const VerificationMeta('gitProvider');
  @override
  late final GeneratedColumn<String> gitProvider = GeneratedColumn<String>(
      'git_provider', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _refMeta = const VerificationMeta('ref');
  @override
  late final GeneratedColumn<String> ref = GeneratedColumn<String>(
      'ref', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _moduleDirMeta =
      const VerificationMeta('moduleDir');
  @override
  late final GeneratedColumn<String> moduleDir = GeneratedColumn<String>(
      'module_dir', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _startedAtMeta =
      const VerificationMeta('startedAt');
  @override
  late final GeneratedColumn<DateTime> startedAt = GeneratedColumn<DateTime>(
      'started_at', aliasedName, false,
      type: DriftSqlType.dateTime, requiredDuringInsert: true);
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
      'status', aliasedName, false,
      type: DriftSqlType.string,
      requiredDuringInsert: false,
      defaultValue: const Constant('running'));
  static const VerificationMeta _urlMeta = const VerificationMeta('url');
  @override
  late final GeneratedColumn<String> url = GeneratedColumn<String>(
      'url', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _errorReasonMeta =
      const VerificationMeta('errorReason');
  @override
  late final GeneratedColumn<String> errorReason = GeneratedColumn<String>(
      'error_reason', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _completedAtMeta =
      const VerificationMeta('completedAt');
  @override
  late final GeneratedColumn<DateTime> completedAt = GeneratedColumn<DateTime>(
      'completed_at', aliasedName, true,
      type: DriftSqlType.dateTime, requiredDuringInsert: false);
  @override
  List<GeneratedColumn> get $columns => [
        accountId,
        jobId,
        kind,
        repoFullName,
        gitProvider,
        ref,
        moduleDir,
        startedAt,
        status,
        url,
        errorReason,
        completedAt
      ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'background_jobs';
  @override
  VerificationContext validateIntegrity(Insertable<BackgroundJob> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('account_id')) {
      context.handle(_accountIdMeta,
          accountId.isAcceptableOrUnknown(data['account_id']!, _accountIdMeta));
    } else if (isInserting) {
      context.missing(_accountIdMeta);
    }
    if (data.containsKey('job_id')) {
      context.handle(
          _jobIdMeta, jobId.isAcceptableOrUnknown(data['job_id']!, _jobIdMeta));
    } else if (isInserting) {
      context.missing(_jobIdMeta);
    }
    if (data.containsKey('kind')) {
      context.handle(
          _kindMeta, kind.isAcceptableOrUnknown(data['kind']!, _kindMeta));
    } else if (isInserting) {
      context.missing(_kindMeta);
    }
    if (data.containsKey('repo_full_name')) {
      context.handle(
          _repoFullNameMeta,
          repoFullName.isAcceptableOrUnknown(
              data['repo_full_name']!, _repoFullNameMeta));
    } else if (isInserting) {
      context.missing(_repoFullNameMeta);
    }
    if (data.containsKey('git_provider')) {
      context.handle(
          _gitProviderMeta,
          gitProvider.isAcceptableOrUnknown(
              data['git_provider']!, _gitProviderMeta));
    } else if (isInserting) {
      context.missing(_gitProviderMeta);
    }
    if (data.containsKey('ref')) {
      context.handle(
          _refMeta, ref.isAcceptableOrUnknown(data['ref']!, _refMeta));
    }
    if (data.containsKey('module_dir')) {
      context.handle(_moduleDirMeta,
          moduleDir.isAcceptableOrUnknown(data['module_dir']!, _moduleDirMeta));
    }
    if (data.containsKey('started_at')) {
      context.handle(_startedAtMeta,
          startedAt.isAcceptableOrUnknown(data['started_at']!, _startedAtMeta));
    } else if (isInserting) {
      context.missing(_startedAtMeta);
    }
    if (data.containsKey('status')) {
      context.handle(_statusMeta,
          status.isAcceptableOrUnknown(data['status']!, _statusMeta));
    }
    if (data.containsKey('url')) {
      context.handle(
          _urlMeta, url.isAcceptableOrUnknown(data['url']!, _urlMeta));
    }
    if (data.containsKey('error_reason')) {
      context.handle(
          _errorReasonMeta,
          errorReason.isAcceptableOrUnknown(
              data['error_reason']!, _errorReasonMeta));
    }
    if (data.containsKey('completed_at')) {
      context.handle(
          _completedAtMeta,
          completedAt.isAcceptableOrUnknown(
              data['completed_at']!, _completedAtMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {accountId, jobId};
  @override
  BackgroundJob map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return BackgroundJob(
      accountId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}account_id'])!,
      jobId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}job_id'])!,
      kind: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}kind'])!,
      repoFullName: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}repo_full_name'])!,
      gitProvider: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}git_provider'])!,
      ref: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}ref']),
      moduleDir: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}module_dir']),
      startedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}started_at'])!,
      status: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}status'])!,
      url: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}url']),
      errorReason: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}error_reason']),
      completedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.dateTime, data['${effectivePrefix}completed_at']),
    );
  }

  @override
  $BackgroundJobsTable createAlias(String alias) {
    return $BackgroundJobsTable(attachedDatabase, alias);
  }
}

class BackgroundJob extends DataClass implements Insertable<BackgroundJob> {
  final String accountId;
  final String jobId;
  final String kind;
  final String repoFullName;
  final String gitProvider;
  final String? ref;
  final String? moduleDir;
  final DateTime startedAt;
  final String status;
  final String? url;
  final String? errorReason;
  final DateTime? completedAt;
  const BackgroundJob(
      {required this.accountId,
      required this.jobId,
      required this.kind,
      required this.repoFullName,
      required this.gitProvider,
      this.ref,
      this.moduleDir,
      required this.startedAt,
      required this.status,
      this.url,
      this.errorReason,
      this.completedAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['account_id'] = Variable<String>(accountId);
    map['job_id'] = Variable<String>(jobId);
    map['kind'] = Variable<String>(kind);
    map['repo_full_name'] = Variable<String>(repoFullName);
    map['git_provider'] = Variable<String>(gitProvider);
    if (!nullToAbsent || ref != null) {
      map['ref'] = Variable<String>(ref);
    }
    if (!nullToAbsent || moduleDir != null) {
      map['module_dir'] = Variable<String>(moduleDir);
    }
    map['started_at'] = Variable<DateTime>(startedAt);
    map['status'] = Variable<String>(status);
    if (!nullToAbsent || url != null) {
      map['url'] = Variable<String>(url);
    }
    if (!nullToAbsent || errorReason != null) {
      map['error_reason'] = Variable<String>(errorReason);
    }
    if (!nullToAbsent || completedAt != null) {
      map['completed_at'] = Variable<DateTime>(completedAt);
    }
    return map;
  }

  BackgroundJobsCompanion toCompanion(bool nullToAbsent) {
    return BackgroundJobsCompanion(
      accountId: Value(accountId),
      jobId: Value(jobId),
      kind: Value(kind),
      repoFullName: Value(repoFullName),
      gitProvider: Value(gitProvider),
      ref: ref == null && nullToAbsent ? const Value.absent() : Value(ref),
      moduleDir: moduleDir == null && nullToAbsent
          ? const Value.absent()
          : Value(moduleDir),
      startedAt: Value(startedAt),
      status: Value(status),
      url: url == null && nullToAbsent ? const Value.absent() : Value(url),
      errorReason: errorReason == null && nullToAbsent
          ? const Value.absent()
          : Value(errorReason),
      completedAt: completedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(completedAt),
    );
  }

  factory BackgroundJob.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return BackgroundJob(
      accountId: serializer.fromJson<String>(json['accountId']),
      jobId: serializer.fromJson<String>(json['jobId']),
      kind: serializer.fromJson<String>(json['kind']),
      repoFullName: serializer.fromJson<String>(json['repoFullName']),
      gitProvider: serializer.fromJson<String>(json['gitProvider']),
      ref: serializer.fromJson<String?>(json['ref']),
      moduleDir: serializer.fromJson<String?>(json['moduleDir']),
      startedAt: serializer.fromJson<DateTime>(json['startedAt']),
      status: serializer.fromJson<String>(json['status']),
      url: serializer.fromJson<String?>(json['url']),
      errorReason: serializer.fromJson<String?>(json['errorReason']),
      completedAt: serializer.fromJson<DateTime?>(json['completedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'accountId': serializer.toJson<String>(accountId),
      'jobId': serializer.toJson<String>(jobId),
      'kind': serializer.toJson<String>(kind),
      'repoFullName': serializer.toJson<String>(repoFullName),
      'gitProvider': serializer.toJson<String>(gitProvider),
      'ref': serializer.toJson<String?>(ref),
      'moduleDir': serializer.toJson<String?>(moduleDir),
      'startedAt': serializer.toJson<DateTime>(startedAt),
      'status': serializer.toJson<String>(status),
      'url': serializer.toJson<String?>(url),
      'errorReason': serializer.toJson<String?>(errorReason),
      'completedAt': serializer.toJson<DateTime?>(completedAt),
    };
  }

  BackgroundJob copyWith(
          {String? accountId,
          String? jobId,
          String? kind,
          String? repoFullName,
          String? gitProvider,
          Value<String?> ref = const Value.absent(),
          Value<String?> moduleDir = const Value.absent(),
          DateTime? startedAt,
          String? status,
          Value<String?> url = const Value.absent(),
          Value<String?> errorReason = const Value.absent(),
          Value<DateTime?> completedAt = const Value.absent()}) =>
      BackgroundJob(
        accountId: accountId ?? this.accountId,
        jobId: jobId ?? this.jobId,
        kind: kind ?? this.kind,
        repoFullName: repoFullName ?? this.repoFullName,
        gitProvider: gitProvider ?? this.gitProvider,
        ref: ref.present ? ref.value : this.ref,
        moduleDir: moduleDir.present ? moduleDir.value : this.moduleDir,
        startedAt: startedAt ?? this.startedAt,
        status: status ?? this.status,
        url: url.present ? url.value : this.url,
        errorReason: errorReason.present ? errorReason.value : this.errorReason,
        completedAt: completedAt.present ? completedAt.value : this.completedAt,
      );
  BackgroundJob copyWithCompanion(BackgroundJobsCompanion data) {
    return BackgroundJob(
      accountId: data.accountId.present ? data.accountId.value : this.accountId,
      jobId: data.jobId.present ? data.jobId.value : this.jobId,
      kind: data.kind.present ? data.kind.value : this.kind,
      repoFullName: data.repoFullName.present
          ? data.repoFullName.value
          : this.repoFullName,
      gitProvider:
          data.gitProvider.present ? data.gitProvider.value : this.gitProvider,
      ref: data.ref.present ? data.ref.value : this.ref,
      moduleDir: data.moduleDir.present ? data.moduleDir.value : this.moduleDir,
      startedAt: data.startedAt.present ? data.startedAt.value : this.startedAt,
      status: data.status.present ? data.status.value : this.status,
      url: data.url.present ? data.url.value : this.url,
      errorReason:
          data.errorReason.present ? data.errorReason.value : this.errorReason,
      completedAt:
          data.completedAt.present ? data.completedAt.value : this.completedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('BackgroundJob(')
          ..write('accountId: $accountId, ')
          ..write('jobId: $jobId, ')
          ..write('kind: $kind, ')
          ..write('repoFullName: $repoFullName, ')
          ..write('gitProvider: $gitProvider, ')
          ..write('ref: $ref, ')
          ..write('moduleDir: $moduleDir, ')
          ..write('startedAt: $startedAt, ')
          ..write('status: $status, ')
          ..write('url: $url, ')
          ..write('errorReason: $errorReason, ')
          ..write('completedAt: $completedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
      accountId,
      jobId,
      kind,
      repoFullName,
      gitProvider,
      ref,
      moduleDir,
      startedAt,
      status,
      url,
      errorReason,
      completedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is BackgroundJob &&
          other.accountId == this.accountId &&
          other.jobId == this.jobId &&
          other.kind == this.kind &&
          other.repoFullName == this.repoFullName &&
          other.gitProvider == this.gitProvider &&
          other.ref == this.ref &&
          other.moduleDir == this.moduleDir &&
          other.startedAt == this.startedAt &&
          other.status == this.status &&
          other.url == this.url &&
          other.errorReason == this.errorReason &&
          other.completedAt == this.completedAt);
}

class BackgroundJobsCompanion extends UpdateCompanion<BackgroundJob> {
  final Value<String> accountId;
  final Value<String> jobId;
  final Value<String> kind;
  final Value<String> repoFullName;
  final Value<String> gitProvider;
  final Value<String?> ref;
  final Value<String?> moduleDir;
  final Value<DateTime> startedAt;
  final Value<String> status;
  final Value<String?> url;
  final Value<String?> errorReason;
  final Value<DateTime?> completedAt;
  final Value<int> rowid;
  const BackgroundJobsCompanion({
    this.accountId = const Value.absent(),
    this.jobId = const Value.absent(),
    this.kind = const Value.absent(),
    this.repoFullName = const Value.absent(),
    this.gitProvider = const Value.absent(),
    this.ref = const Value.absent(),
    this.moduleDir = const Value.absent(),
    this.startedAt = const Value.absent(),
    this.status = const Value.absent(),
    this.url = const Value.absent(),
    this.errorReason = const Value.absent(),
    this.completedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  BackgroundJobsCompanion.insert({
    required String accountId,
    required String jobId,
    required String kind,
    required String repoFullName,
    required String gitProvider,
    this.ref = const Value.absent(),
    this.moduleDir = const Value.absent(),
    required DateTime startedAt,
    this.status = const Value.absent(),
    this.url = const Value.absent(),
    this.errorReason = const Value.absent(),
    this.completedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : accountId = Value(accountId),
        jobId = Value(jobId),
        kind = Value(kind),
        repoFullName = Value(repoFullName),
        gitProvider = Value(gitProvider),
        startedAt = Value(startedAt);
  static Insertable<BackgroundJob> custom({
    Expression<String>? accountId,
    Expression<String>? jobId,
    Expression<String>? kind,
    Expression<String>? repoFullName,
    Expression<String>? gitProvider,
    Expression<String>? ref,
    Expression<String>? moduleDir,
    Expression<DateTime>? startedAt,
    Expression<String>? status,
    Expression<String>? url,
    Expression<String>? errorReason,
    Expression<DateTime>? completedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (accountId != null) 'account_id': accountId,
      if (jobId != null) 'job_id': jobId,
      if (kind != null) 'kind': kind,
      if (repoFullName != null) 'repo_full_name': repoFullName,
      if (gitProvider != null) 'git_provider': gitProvider,
      if (ref != null) 'ref': ref,
      if (moduleDir != null) 'module_dir': moduleDir,
      if (startedAt != null) 'started_at': startedAt,
      if (status != null) 'status': status,
      if (url != null) 'url': url,
      if (errorReason != null) 'error_reason': errorReason,
      if (completedAt != null) 'completed_at': completedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  BackgroundJobsCompanion copyWith(
      {Value<String>? accountId,
      Value<String>? jobId,
      Value<String>? kind,
      Value<String>? repoFullName,
      Value<String>? gitProvider,
      Value<String?>? ref,
      Value<String?>? moduleDir,
      Value<DateTime>? startedAt,
      Value<String>? status,
      Value<String?>? url,
      Value<String?>? errorReason,
      Value<DateTime?>? completedAt,
      Value<int>? rowid}) {
    return BackgroundJobsCompanion(
      accountId: accountId ?? this.accountId,
      jobId: jobId ?? this.jobId,
      kind: kind ?? this.kind,
      repoFullName: repoFullName ?? this.repoFullName,
      gitProvider: gitProvider ?? this.gitProvider,
      ref: ref ?? this.ref,
      moduleDir: moduleDir ?? this.moduleDir,
      startedAt: startedAt ?? this.startedAt,
      status: status ?? this.status,
      url: url ?? this.url,
      errorReason: errorReason ?? this.errorReason,
      completedAt: completedAt ?? this.completedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (accountId.present) {
      map['account_id'] = Variable<String>(accountId.value);
    }
    if (jobId.present) {
      map['job_id'] = Variable<String>(jobId.value);
    }
    if (kind.present) {
      map['kind'] = Variable<String>(kind.value);
    }
    if (repoFullName.present) {
      map['repo_full_name'] = Variable<String>(repoFullName.value);
    }
    if (gitProvider.present) {
      map['git_provider'] = Variable<String>(gitProvider.value);
    }
    if (ref.present) {
      map['ref'] = Variable<String>(ref.value);
    }
    if (moduleDir.present) {
      map['module_dir'] = Variable<String>(moduleDir.value);
    }
    if (startedAt.present) {
      map['started_at'] = Variable<DateTime>(startedAt.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (url.present) {
      map['url'] = Variable<String>(url.value);
    }
    if (errorReason.present) {
      map['error_reason'] = Variable<String>(errorReason.value);
    }
    if (completedAt.present) {
      map['completed_at'] = Variable<DateTime>(completedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('BackgroundJobsCompanion(')
          ..write('accountId: $accountId, ')
          ..write('jobId: $jobId, ')
          ..write('kind: $kind, ')
          ..write('repoFullName: $repoFullName, ')
          ..write('gitProvider: $gitProvider, ')
          ..write('ref: $ref, ')
          ..write('moduleDir: $moduleDir, ')
          ..write('startedAt: $startedAt, ')
          ..write('status: $status, ')
          ..write('url: $url, ')
          ..write('errorReason: $errorReason, ')
          ..write('completedAt: $completedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

abstract class _$AppDatabase extends GeneratedDatabase {
  _$AppDatabase(QueryExecutor e) : super(e);
  $AppDatabaseManager get managers => $AppDatabaseManager(this);
  late final $CacheMetaTable cacheMeta = $CacheMetaTable(this);
  late final $CacheConversationsTable cacheConversations =
      $CacheConversationsTable(this);
  late final $CacheRepositoriesTable cacheRepositories =
      $CacheRepositoriesTable(this);
  late final $CacheEventsTable cacheEvents = $CacheEventsTable(this);
  late final $CacheProfilesTable cacheProfiles = $CacheProfilesTable(this);
  late final $CacheActiveProfileTable cacheActiveProfile =
      $CacheActiveProfileTable(this);
  late final $CacheSettingsTable cacheSettings = $CacheSettingsTable(this);
  late final $OutboxPromptsTable outboxPrompts = $OutboxPromptsTable(this);
  late final $LocalModelsTable localModels = $LocalModelsTable(this);
  late final $OfflineProjectsTable offlineProjects =
      $OfflineProjectsTable(this);
  late final $OfflineEditReposTable offlineEditRepos =
      $OfflineEditReposTable(this);
  late final $LocalConversationsTable localConversations =
      $LocalConversationsTable(this);
  late final $LocalEventsTable localEvents = $LocalEventsTable(this);
  late final $IdeChatCacheTable ideChatCache = $IdeChatCacheTable(this);
  late final $InstalledTargetsTable installedTargets =
      $InstalledTargetsTable(this);
  late final $BackgroundJobsTable backgroundJobs = $BackgroundJobsTable(this);
  late final ConversationsDao conversationsDao =
      ConversationsDao(this as AppDatabase);
  late final RepositoriesDao repositoriesDao =
      RepositoriesDao(this as AppDatabase);
  late final EventsDao eventsDao = EventsDao(this as AppDatabase);
  late final ProfilesDao profilesDao = ProfilesDao(this as AppDatabase);
  late final SettingsDao settingsDao = SettingsDao(this as AppDatabase);
  late final OutboxDao outboxDao = OutboxDao(this as AppDatabase);
  late final LocalModelsDao localModelsDao =
      LocalModelsDao(this as AppDatabase);
  late final OfflineProjectsDao offlineProjectsDao =
      OfflineProjectsDao(this as AppDatabase);
  late final OfflineEditReposDao offlineEditReposDao =
      OfflineEditReposDao(this as AppDatabase);
  late final LocalConversationsDao localConversationsDao =
      LocalConversationsDao(this as AppDatabase);
  late final LocalEventsDao localEventsDao =
      LocalEventsDao(this as AppDatabase);
  late final InstalledTargetsDao installedTargetsDao =
      InstalledTargetsDao(this as AppDatabase);
  late final BackgroundJobsDao backgroundJobsDao =
      BackgroundJobsDao(this as AppDatabase);
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
        cacheMeta,
        cacheConversations,
        cacheRepositories,
        cacheEvents,
        cacheProfiles,
        cacheActiveProfile,
        cacheSettings,
        outboxPrompts,
        localModels,
        offlineProjects,
        offlineEditRepos,
        localConversations,
        localEvents,
        ideChatCache,
        installedTargets,
        backgroundJobs
      ];
}

typedef $$CacheMetaTableCreateCompanionBuilder = CacheMetaCompanion Function({
  required String key,
  required String value,
  Value<DateTime?> updatedAt,
  Value<int> rowid,
});
typedef $$CacheMetaTableUpdateCompanionBuilder = CacheMetaCompanion Function({
  Value<String> key,
  Value<String> value,
  Value<DateTime?> updatedAt,
  Value<int> rowid,
});

class $$CacheMetaTableFilterComposer
    extends Composer<_$AppDatabase, $CacheMetaTable> {
  $$CacheMetaTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get key => $composableBuilder(
      column: $table.key, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get value => $composableBuilder(
      column: $table.value, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
      column: $table.updatedAt, builder: (column) => ColumnFilters(column));
}

class $$CacheMetaTableOrderingComposer
    extends Composer<_$AppDatabase, $CacheMetaTable> {
  $$CacheMetaTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get key => $composableBuilder(
      column: $table.key, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get value => $composableBuilder(
      column: $table.value, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
      column: $table.updatedAt, builder: (column) => ColumnOrderings(column));
}

class $$CacheMetaTableAnnotationComposer
    extends Composer<_$AppDatabase, $CacheMetaTable> {
  $$CacheMetaTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get key =>
      $composableBuilder(column: $table.key, builder: (column) => column);

  GeneratedColumn<String> get value =>
      $composableBuilder(column: $table.value, builder: (column) => column);

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);
}

class $$CacheMetaTableTableManager extends RootTableManager<
    _$AppDatabase,
    $CacheMetaTable,
    CacheMetaData,
    $$CacheMetaTableFilterComposer,
    $$CacheMetaTableOrderingComposer,
    $$CacheMetaTableAnnotationComposer,
    $$CacheMetaTableCreateCompanionBuilder,
    $$CacheMetaTableUpdateCompanionBuilder,
    (
      CacheMetaData,
      BaseReferences<_$AppDatabase, $CacheMetaTable, CacheMetaData>
    ),
    CacheMetaData,
    PrefetchHooks Function()> {
  $$CacheMetaTableTableManager(_$AppDatabase db, $CacheMetaTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$CacheMetaTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$CacheMetaTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$CacheMetaTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> key = const Value.absent(),
            Value<String> value = const Value.absent(),
            Value<DateTime?> updatedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheMetaCompanion(
            key: key,
            value: value,
            updatedAt: updatedAt,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String key,
            required String value,
            Value<DateTime?> updatedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheMetaCompanion.insert(
            key: key,
            value: value,
            updatedAt: updatedAt,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$CacheMetaTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $CacheMetaTable,
    CacheMetaData,
    $$CacheMetaTableFilterComposer,
    $$CacheMetaTableOrderingComposer,
    $$CacheMetaTableAnnotationComposer,
    $$CacheMetaTableCreateCompanionBuilder,
    $$CacheMetaTableUpdateCompanionBuilder,
    (
      CacheMetaData,
      BaseReferences<_$AppDatabase, $CacheMetaTable, CacheMetaData>
    ),
    CacheMetaData,
    PrefetchHooks Function()>;
typedef $$CacheConversationsTableCreateCompanionBuilder
    = CacheConversationsCompanion Function({
  required String accountId,
  required String id,
  Value<String?> selectedRepository,
  Value<String?> title,
  Value<String?> status,
  Value<String?> sandboxId,
  Value<DateTime?> lastUpdatedAt,
  required String rawJson,
  Value<DateTime> cachedAt,
  Value<int> rowid,
});
typedef $$CacheConversationsTableUpdateCompanionBuilder
    = CacheConversationsCompanion Function({
  Value<String> accountId,
  Value<String> id,
  Value<String?> selectedRepository,
  Value<String?> title,
  Value<String?> status,
  Value<String?> sandboxId,
  Value<DateTime?> lastUpdatedAt,
  Value<String> rawJson,
  Value<DateTime> cachedAt,
  Value<int> rowid,
});

class $$CacheConversationsTableFilterComposer
    extends Composer<_$AppDatabase, $CacheConversationsTable> {
  $$CacheConversationsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get selectedRepository => $composableBuilder(
      column: $table.selectedRepository,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get title => $composableBuilder(
      column: $table.title, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get status => $composableBuilder(
      column: $table.status, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get sandboxId => $composableBuilder(
      column: $table.sandboxId, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get lastUpdatedAt => $composableBuilder(
      column: $table.lastUpdatedAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get rawJson => $composableBuilder(
      column: $table.rawJson, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get cachedAt => $composableBuilder(
      column: $table.cachedAt, builder: (column) => ColumnFilters(column));
}

class $$CacheConversationsTableOrderingComposer
    extends Composer<_$AppDatabase, $CacheConversationsTable> {
  $$CacheConversationsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get selectedRepository => $composableBuilder(
      column: $table.selectedRepository,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get title => $composableBuilder(
      column: $table.title, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get status => $composableBuilder(
      column: $table.status, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get sandboxId => $composableBuilder(
      column: $table.sandboxId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get lastUpdatedAt => $composableBuilder(
      column: $table.lastUpdatedAt,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get rawJson => $composableBuilder(
      column: $table.rawJson, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get cachedAt => $composableBuilder(
      column: $table.cachedAt, builder: (column) => ColumnOrderings(column));
}

class $$CacheConversationsTableAnnotationComposer
    extends Composer<_$AppDatabase, $CacheConversationsTable> {
  $$CacheConversationsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get selectedRepository => $composableBuilder(
      column: $table.selectedRepository, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<String> get sandboxId =>
      $composableBuilder(column: $table.sandboxId, builder: (column) => column);

  GeneratedColumn<DateTime> get lastUpdatedAt => $composableBuilder(
      column: $table.lastUpdatedAt, builder: (column) => column);

  GeneratedColumn<String> get rawJson =>
      $composableBuilder(column: $table.rawJson, builder: (column) => column);

  GeneratedColumn<DateTime> get cachedAt =>
      $composableBuilder(column: $table.cachedAt, builder: (column) => column);
}

class $$CacheConversationsTableTableManager extends RootTableManager<
    _$AppDatabase,
    $CacheConversationsTable,
    CacheConversation,
    $$CacheConversationsTableFilterComposer,
    $$CacheConversationsTableOrderingComposer,
    $$CacheConversationsTableAnnotationComposer,
    $$CacheConversationsTableCreateCompanionBuilder,
    $$CacheConversationsTableUpdateCompanionBuilder,
    (
      CacheConversation,
      BaseReferences<_$AppDatabase, $CacheConversationsTable, CacheConversation>
    ),
    CacheConversation,
    PrefetchHooks Function()> {
  $$CacheConversationsTableTableManager(
      _$AppDatabase db, $CacheConversationsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$CacheConversationsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$CacheConversationsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$CacheConversationsTableAnnotationComposer(
                  $db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> accountId = const Value.absent(),
            Value<String> id = const Value.absent(),
            Value<String?> selectedRepository = const Value.absent(),
            Value<String?> title = const Value.absent(),
            Value<String?> status = const Value.absent(),
            Value<String?> sandboxId = const Value.absent(),
            Value<DateTime?> lastUpdatedAt = const Value.absent(),
            Value<String> rawJson = const Value.absent(),
            Value<DateTime> cachedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheConversationsCompanion(
            accountId: accountId,
            id: id,
            selectedRepository: selectedRepository,
            title: title,
            status: status,
            sandboxId: sandboxId,
            lastUpdatedAt: lastUpdatedAt,
            rawJson: rawJson,
            cachedAt: cachedAt,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String accountId,
            required String id,
            Value<String?> selectedRepository = const Value.absent(),
            Value<String?> title = const Value.absent(),
            Value<String?> status = const Value.absent(),
            Value<String?> sandboxId = const Value.absent(),
            Value<DateTime?> lastUpdatedAt = const Value.absent(),
            required String rawJson,
            Value<DateTime> cachedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheConversationsCompanion.insert(
            accountId: accountId,
            id: id,
            selectedRepository: selectedRepository,
            title: title,
            status: status,
            sandboxId: sandboxId,
            lastUpdatedAt: lastUpdatedAt,
            rawJson: rawJson,
            cachedAt: cachedAt,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$CacheConversationsTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $CacheConversationsTable,
    CacheConversation,
    $$CacheConversationsTableFilterComposer,
    $$CacheConversationsTableOrderingComposer,
    $$CacheConversationsTableAnnotationComposer,
    $$CacheConversationsTableCreateCompanionBuilder,
    $$CacheConversationsTableUpdateCompanionBuilder,
    (
      CacheConversation,
      BaseReferences<_$AppDatabase, $CacheConversationsTable, CacheConversation>
    ),
    CacheConversation,
    PrefetchHooks Function()>;
typedef $$CacheRepositoriesTableCreateCompanionBuilder
    = CacheRepositoriesCompanion Function({
  required String accountId,
  required String gitProvider,
  required String fullName,
  Value<bool?> isPrivate,
  Value<String?> description,
  required String rawJson,
  Value<DateTime> cachedAt,
  Value<int> rowid,
});
typedef $$CacheRepositoriesTableUpdateCompanionBuilder
    = CacheRepositoriesCompanion Function({
  Value<String> accountId,
  Value<String> gitProvider,
  Value<String> fullName,
  Value<bool?> isPrivate,
  Value<String?> description,
  Value<String> rawJson,
  Value<DateTime> cachedAt,
  Value<int> rowid,
});

class $$CacheRepositoriesTableFilterComposer
    extends Composer<_$AppDatabase, $CacheRepositoriesTable> {
  $$CacheRepositoriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get gitProvider => $composableBuilder(
      column: $table.gitProvider, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get fullName => $composableBuilder(
      column: $table.fullName, builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get isPrivate => $composableBuilder(
      column: $table.isPrivate, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get description => $composableBuilder(
      column: $table.description, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get rawJson => $composableBuilder(
      column: $table.rawJson, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get cachedAt => $composableBuilder(
      column: $table.cachedAt, builder: (column) => ColumnFilters(column));
}

class $$CacheRepositoriesTableOrderingComposer
    extends Composer<_$AppDatabase, $CacheRepositoriesTable> {
  $$CacheRepositoriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get gitProvider => $composableBuilder(
      column: $table.gitProvider, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get fullName => $composableBuilder(
      column: $table.fullName, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get isPrivate => $composableBuilder(
      column: $table.isPrivate, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get description => $composableBuilder(
      column: $table.description, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get rawJson => $composableBuilder(
      column: $table.rawJson, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get cachedAt => $composableBuilder(
      column: $table.cachedAt, builder: (column) => ColumnOrderings(column));
}

class $$CacheRepositoriesTableAnnotationComposer
    extends Composer<_$AppDatabase, $CacheRepositoriesTable> {
  $$CacheRepositoriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get gitProvider => $composableBuilder(
      column: $table.gitProvider, builder: (column) => column);

  GeneratedColumn<String> get fullName =>
      $composableBuilder(column: $table.fullName, builder: (column) => column);

  GeneratedColumn<bool> get isPrivate =>
      $composableBuilder(column: $table.isPrivate, builder: (column) => column);

  GeneratedColumn<String> get description => $composableBuilder(
      column: $table.description, builder: (column) => column);

  GeneratedColumn<String> get rawJson =>
      $composableBuilder(column: $table.rawJson, builder: (column) => column);

  GeneratedColumn<DateTime> get cachedAt =>
      $composableBuilder(column: $table.cachedAt, builder: (column) => column);
}

class $$CacheRepositoriesTableTableManager extends RootTableManager<
    _$AppDatabase,
    $CacheRepositoriesTable,
    CacheRepository,
    $$CacheRepositoriesTableFilterComposer,
    $$CacheRepositoriesTableOrderingComposer,
    $$CacheRepositoriesTableAnnotationComposer,
    $$CacheRepositoriesTableCreateCompanionBuilder,
    $$CacheRepositoriesTableUpdateCompanionBuilder,
    (
      CacheRepository,
      BaseReferences<_$AppDatabase, $CacheRepositoriesTable, CacheRepository>
    ),
    CacheRepository,
    PrefetchHooks Function()> {
  $$CacheRepositoriesTableTableManager(
      _$AppDatabase db, $CacheRepositoriesTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$CacheRepositoriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$CacheRepositoriesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$CacheRepositoriesTableAnnotationComposer(
                  $db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> accountId = const Value.absent(),
            Value<String> gitProvider = const Value.absent(),
            Value<String> fullName = const Value.absent(),
            Value<bool?> isPrivate = const Value.absent(),
            Value<String?> description = const Value.absent(),
            Value<String> rawJson = const Value.absent(),
            Value<DateTime> cachedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheRepositoriesCompanion(
            accountId: accountId,
            gitProvider: gitProvider,
            fullName: fullName,
            isPrivate: isPrivate,
            description: description,
            rawJson: rawJson,
            cachedAt: cachedAt,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String accountId,
            required String gitProvider,
            required String fullName,
            Value<bool?> isPrivate = const Value.absent(),
            Value<String?> description = const Value.absent(),
            required String rawJson,
            Value<DateTime> cachedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheRepositoriesCompanion.insert(
            accountId: accountId,
            gitProvider: gitProvider,
            fullName: fullName,
            isPrivate: isPrivate,
            description: description,
            rawJson: rawJson,
            cachedAt: cachedAt,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$CacheRepositoriesTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $CacheRepositoriesTable,
    CacheRepository,
    $$CacheRepositoriesTableFilterComposer,
    $$CacheRepositoriesTableOrderingComposer,
    $$CacheRepositoriesTableAnnotationComposer,
    $$CacheRepositoriesTableCreateCompanionBuilder,
    $$CacheRepositoriesTableUpdateCompanionBuilder,
    (
      CacheRepository,
      BaseReferences<_$AppDatabase, $CacheRepositoriesTable, CacheRepository>
    ),
    CacheRepository,
    PrefetchHooks Function()>;
typedef $$CacheEventsTableCreateCompanionBuilder = CacheEventsCompanion
    Function({
  required String accountId,
  required String conversationId,
  required String eventId,
  required int seq,
  required String rawJson,
  Value<DateTime> cachedAt,
  Value<int> rowid,
});
typedef $$CacheEventsTableUpdateCompanionBuilder = CacheEventsCompanion
    Function({
  Value<String> accountId,
  Value<String> conversationId,
  Value<String> eventId,
  Value<int> seq,
  Value<String> rawJson,
  Value<DateTime> cachedAt,
  Value<int> rowid,
});

class $$CacheEventsTableFilterComposer
    extends Composer<_$AppDatabase, $CacheEventsTable> {
  $$CacheEventsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get conversationId => $composableBuilder(
      column: $table.conversationId,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get eventId => $composableBuilder(
      column: $table.eventId, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get seq => $composableBuilder(
      column: $table.seq, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get rawJson => $composableBuilder(
      column: $table.rawJson, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get cachedAt => $composableBuilder(
      column: $table.cachedAt, builder: (column) => ColumnFilters(column));
}

class $$CacheEventsTableOrderingComposer
    extends Composer<_$AppDatabase, $CacheEventsTable> {
  $$CacheEventsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get conversationId => $composableBuilder(
      column: $table.conversationId,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get eventId => $composableBuilder(
      column: $table.eventId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get seq => $composableBuilder(
      column: $table.seq, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get rawJson => $composableBuilder(
      column: $table.rawJson, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get cachedAt => $composableBuilder(
      column: $table.cachedAt, builder: (column) => ColumnOrderings(column));
}

class $$CacheEventsTableAnnotationComposer
    extends Composer<_$AppDatabase, $CacheEventsTable> {
  $$CacheEventsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get conversationId => $composableBuilder(
      column: $table.conversationId, builder: (column) => column);

  GeneratedColumn<String> get eventId =>
      $composableBuilder(column: $table.eventId, builder: (column) => column);

  GeneratedColumn<int> get seq =>
      $composableBuilder(column: $table.seq, builder: (column) => column);

  GeneratedColumn<String> get rawJson =>
      $composableBuilder(column: $table.rawJson, builder: (column) => column);

  GeneratedColumn<DateTime> get cachedAt =>
      $composableBuilder(column: $table.cachedAt, builder: (column) => column);
}

class $$CacheEventsTableTableManager extends RootTableManager<
    _$AppDatabase,
    $CacheEventsTable,
    CacheEvent,
    $$CacheEventsTableFilterComposer,
    $$CacheEventsTableOrderingComposer,
    $$CacheEventsTableAnnotationComposer,
    $$CacheEventsTableCreateCompanionBuilder,
    $$CacheEventsTableUpdateCompanionBuilder,
    (CacheEvent, BaseReferences<_$AppDatabase, $CacheEventsTable, CacheEvent>),
    CacheEvent,
    PrefetchHooks Function()> {
  $$CacheEventsTableTableManager(_$AppDatabase db, $CacheEventsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$CacheEventsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$CacheEventsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$CacheEventsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> accountId = const Value.absent(),
            Value<String> conversationId = const Value.absent(),
            Value<String> eventId = const Value.absent(),
            Value<int> seq = const Value.absent(),
            Value<String> rawJson = const Value.absent(),
            Value<DateTime> cachedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheEventsCompanion(
            accountId: accountId,
            conversationId: conversationId,
            eventId: eventId,
            seq: seq,
            rawJson: rawJson,
            cachedAt: cachedAt,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String accountId,
            required String conversationId,
            required String eventId,
            required int seq,
            required String rawJson,
            Value<DateTime> cachedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheEventsCompanion.insert(
            accountId: accountId,
            conversationId: conversationId,
            eventId: eventId,
            seq: seq,
            rawJson: rawJson,
            cachedAt: cachedAt,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$CacheEventsTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $CacheEventsTable,
    CacheEvent,
    $$CacheEventsTableFilterComposer,
    $$CacheEventsTableOrderingComposer,
    $$CacheEventsTableAnnotationComposer,
    $$CacheEventsTableCreateCompanionBuilder,
    $$CacheEventsTableUpdateCompanionBuilder,
    (CacheEvent, BaseReferences<_$AppDatabase, $CacheEventsTable, CacheEvent>),
    CacheEvent,
    PrefetchHooks Function()>;
typedef $$CacheProfilesTableCreateCompanionBuilder = CacheProfilesCompanion
    Function({
  required String accountId,
  required String name,
  required String rawJson,
  Value<DateTime> cachedAt,
  Value<int> rowid,
});
typedef $$CacheProfilesTableUpdateCompanionBuilder = CacheProfilesCompanion
    Function({
  Value<String> accountId,
  Value<String> name,
  Value<String> rawJson,
  Value<DateTime> cachedAt,
  Value<int> rowid,
});

class $$CacheProfilesTableFilterComposer
    extends Composer<_$AppDatabase, $CacheProfilesTable> {
  $$CacheProfilesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get name => $composableBuilder(
      column: $table.name, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get rawJson => $composableBuilder(
      column: $table.rawJson, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get cachedAt => $composableBuilder(
      column: $table.cachedAt, builder: (column) => ColumnFilters(column));
}

class $$CacheProfilesTableOrderingComposer
    extends Composer<_$AppDatabase, $CacheProfilesTable> {
  $$CacheProfilesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get name => $composableBuilder(
      column: $table.name, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get rawJson => $composableBuilder(
      column: $table.rawJson, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get cachedAt => $composableBuilder(
      column: $table.cachedAt, builder: (column) => ColumnOrderings(column));
}

class $$CacheProfilesTableAnnotationComposer
    extends Composer<_$AppDatabase, $CacheProfilesTable> {
  $$CacheProfilesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get rawJson =>
      $composableBuilder(column: $table.rawJson, builder: (column) => column);

  GeneratedColumn<DateTime> get cachedAt =>
      $composableBuilder(column: $table.cachedAt, builder: (column) => column);
}

class $$CacheProfilesTableTableManager extends RootTableManager<
    _$AppDatabase,
    $CacheProfilesTable,
    CacheProfile,
    $$CacheProfilesTableFilterComposer,
    $$CacheProfilesTableOrderingComposer,
    $$CacheProfilesTableAnnotationComposer,
    $$CacheProfilesTableCreateCompanionBuilder,
    $$CacheProfilesTableUpdateCompanionBuilder,
    (
      CacheProfile,
      BaseReferences<_$AppDatabase, $CacheProfilesTable, CacheProfile>
    ),
    CacheProfile,
    PrefetchHooks Function()> {
  $$CacheProfilesTableTableManager(_$AppDatabase db, $CacheProfilesTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$CacheProfilesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$CacheProfilesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$CacheProfilesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> accountId = const Value.absent(),
            Value<String> name = const Value.absent(),
            Value<String> rawJson = const Value.absent(),
            Value<DateTime> cachedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheProfilesCompanion(
            accountId: accountId,
            name: name,
            rawJson: rawJson,
            cachedAt: cachedAt,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String accountId,
            required String name,
            required String rawJson,
            Value<DateTime> cachedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheProfilesCompanion.insert(
            accountId: accountId,
            name: name,
            rawJson: rawJson,
            cachedAt: cachedAt,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$CacheProfilesTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $CacheProfilesTable,
    CacheProfile,
    $$CacheProfilesTableFilterComposer,
    $$CacheProfilesTableOrderingComposer,
    $$CacheProfilesTableAnnotationComposer,
    $$CacheProfilesTableCreateCompanionBuilder,
    $$CacheProfilesTableUpdateCompanionBuilder,
    (
      CacheProfile,
      BaseReferences<_$AppDatabase, $CacheProfilesTable, CacheProfile>
    ),
    CacheProfile,
    PrefetchHooks Function()>;
typedef $$CacheActiveProfileTableCreateCompanionBuilder
    = CacheActiveProfileCompanion Function({
  required String accountId,
  required String name,
  Value<int> rowid,
});
typedef $$CacheActiveProfileTableUpdateCompanionBuilder
    = CacheActiveProfileCompanion Function({
  Value<String> accountId,
  Value<String> name,
  Value<int> rowid,
});

class $$CacheActiveProfileTableFilterComposer
    extends Composer<_$AppDatabase, $CacheActiveProfileTable> {
  $$CacheActiveProfileTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get name => $composableBuilder(
      column: $table.name, builder: (column) => ColumnFilters(column));
}

class $$CacheActiveProfileTableOrderingComposer
    extends Composer<_$AppDatabase, $CacheActiveProfileTable> {
  $$CacheActiveProfileTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get name => $composableBuilder(
      column: $table.name, builder: (column) => ColumnOrderings(column));
}

class $$CacheActiveProfileTableAnnotationComposer
    extends Composer<_$AppDatabase, $CacheActiveProfileTable> {
  $$CacheActiveProfileTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);
}

class $$CacheActiveProfileTableTableManager extends RootTableManager<
    _$AppDatabase,
    $CacheActiveProfileTable,
    CacheActiveProfileData,
    $$CacheActiveProfileTableFilterComposer,
    $$CacheActiveProfileTableOrderingComposer,
    $$CacheActiveProfileTableAnnotationComposer,
    $$CacheActiveProfileTableCreateCompanionBuilder,
    $$CacheActiveProfileTableUpdateCompanionBuilder,
    (
      CacheActiveProfileData,
      BaseReferences<_$AppDatabase, $CacheActiveProfileTable,
          CacheActiveProfileData>
    ),
    CacheActiveProfileData,
    PrefetchHooks Function()> {
  $$CacheActiveProfileTableTableManager(
      _$AppDatabase db, $CacheActiveProfileTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$CacheActiveProfileTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$CacheActiveProfileTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$CacheActiveProfileTableAnnotationComposer(
                  $db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> accountId = const Value.absent(),
            Value<String> name = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheActiveProfileCompanion(
            accountId: accountId,
            name: name,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String accountId,
            required String name,
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheActiveProfileCompanion.insert(
            accountId: accountId,
            name: name,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$CacheActiveProfileTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $CacheActiveProfileTable,
    CacheActiveProfileData,
    $$CacheActiveProfileTableFilterComposer,
    $$CacheActiveProfileTableOrderingComposer,
    $$CacheActiveProfileTableAnnotationComposer,
    $$CacheActiveProfileTableCreateCompanionBuilder,
    $$CacheActiveProfileTableUpdateCompanionBuilder,
    (
      CacheActiveProfileData,
      BaseReferences<_$AppDatabase, $CacheActiveProfileTable,
          CacheActiveProfileData>
    ),
    CacheActiveProfileData,
    PrefetchHooks Function()>;
typedef $$CacheSettingsTableCreateCompanionBuilder = CacheSettingsCompanion
    Function({
  required String accountId,
  required String key,
  required String rawJson,
  Value<DateTime> cachedAt,
  Value<int> rowid,
});
typedef $$CacheSettingsTableUpdateCompanionBuilder = CacheSettingsCompanion
    Function({
  Value<String> accountId,
  Value<String> key,
  Value<String> rawJson,
  Value<DateTime> cachedAt,
  Value<int> rowid,
});

class $$CacheSettingsTableFilterComposer
    extends Composer<_$AppDatabase, $CacheSettingsTable> {
  $$CacheSettingsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get key => $composableBuilder(
      column: $table.key, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get rawJson => $composableBuilder(
      column: $table.rawJson, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get cachedAt => $composableBuilder(
      column: $table.cachedAt, builder: (column) => ColumnFilters(column));
}

class $$CacheSettingsTableOrderingComposer
    extends Composer<_$AppDatabase, $CacheSettingsTable> {
  $$CacheSettingsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get key => $composableBuilder(
      column: $table.key, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get rawJson => $composableBuilder(
      column: $table.rawJson, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get cachedAt => $composableBuilder(
      column: $table.cachedAt, builder: (column) => ColumnOrderings(column));
}

class $$CacheSettingsTableAnnotationComposer
    extends Composer<_$AppDatabase, $CacheSettingsTable> {
  $$CacheSettingsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get key =>
      $composableBuilder(column: $table.key, builder: (column) => column);

  GeneratedColumn<String> get rawJson =>
      $composableBuilder(column: $table.rawJson, builder: (column) => column);

  GeneratedColumn<DateTime> get cachedAt =>
      $composableBuilder(column: $table.cachedAt, builder: (column) => column);
}

class $$CacheSettingsTableTableManager extends RootTableManager<
    _$AppDatabase,
    $CacheSettingsTable,
    CacheSetting,
    $$CacheSettingsTableFilterComposer,
    $$CacheSettingsTableOrderingComposer,
    $$CacheSettingsTableAnnotationComposer,
    $$CacheSettingsTableCreateCompanionBuilder,
    $$CacheSettingsTableUpdateCompanionBuilder,
    (
      CacheSetting,
      BaseReferences<_$AppDatabase, $CacheSettingsTable, CacheSetting>
    ),
    CacheSetting,
    PrefetchHooks Function()> {
  $$CacheSettingsTableTableManager(_$AppDatabase db, $CacheSettingsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$CacheSettingsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$CacheSettingsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$CacheSettingsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> accountId = const Value.absent(),
            Value<String> key = const Value.absent(),
            Value<String> rawJson = const Value.absent(),
            Value<DateTime> cachedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheSettingsCompanion(
            accountId: accountId,
            key: key,
            rawJson: rawJson,
            cachedAt: cachedAt,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String accountId,
            required String key,
            required String rawJson,
            Value<DateTime> cachedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CacheSettingsCompanion.insert(
            accountId: accountId,
            key: key,
            rawJson: rawJson,
            cachedAt: cachedAt,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$CacheSettingsTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $CacheSettingsTable,
    CacheSetting,
    $$CacheSettingsTableFilterComposer,
    $$CacheSettingsTableOrderingComposer,
    $$CacheSettingsTableAnnotationComposer,
    $$CacheSettingsTableCreateCompanionBuilder,
    $$CacheSettingsTableUpdateCompanionBuilder,
    (
      CacheSetting,
      BaseReferences<_$AppDatabase, $CacheSettingsTable, CacheSetting>
    ),
    CacheSetting,
    PrefetchHooks Function()>;
typedef $$OutboxPromptsTableCreateCompanionBuilder = OutboxPromptsCompanion
    Function({
  Value<int> id,
  required String accountId,
  required String conversationId,
  required String body,
  Value<String?> attachmentsJson,
  Value<DateTime> createdAt,
  Value<int> attempts,
  Value<String?> lastError,
});
typedef $$OutboxPromptsTableUpdateCompanionBuilder = OutboxPromptsCompanion
    Function({
  Value<int> id,
  Value<String> accountId,
  Value<String> conversationId,
  Value<String> body,
  Value<String?> attachmentsJson,
  Value<DateTime> createdAt,
  Value<int> attempts,
  Value<String?> lastError,
});

class $$OutboxPromptsTableFilterComposer
    extends Composer<_$AppDatabase, $OutboxPromptsTable> {
  $$OutboxPromptsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get conversationId => $composableBuilder(
      column: $table.conversationId,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get body => $composableBuilder(
      column: $table.body, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get attachmentsJson => $composableBuilder(
      column: $table.attachmentsJson,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
      column: $table.createdAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get attempts => $composableBuilder(
      column: $table.attempts, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get lastError => $composableBuilder(
      column: $table.lastError, builder: (column) => ColumnFilters(column));
}

class $$OutboxPromptsTableOrderingComposer
    extends Composer<_$AppDatabase, $OutboxPromptsTable> {
  $$OutboxPromptsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get conversationId => $composableBuilder(
      column: $table.conversationId,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get body => $composableBuilder(
      column: $table.body, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get attachmentsJson => $composableBuilder(
      column: $table.attachmentsJson,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
      column: $table.createdAt, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get attempts => $composableBuilder(
      column: $table.attempts, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get lastError => $composableBuilder(
      column: $table.lastError, builder: (column) => ColumnOrderings(column));
}

class $$OutboxPromptsTableAnnotationComposer
    extends Composer<_$AppDatabase, $OutboxPromptsTable> {
  $$OutboxPromptsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get conversationId => $composableBuilder(
      column: $table.conversationId, builder: (column) => column);

  GeneratedColumn<String> get body =>
      $composableBuilder(column: $table.body, builder: (column) => column);

  GeneratedColumn<String> get attachmentsJson => $composableBuilder(
      column: $table.attachmentsJson, builder: (column) => column);

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<int> get attempts =>
      $composableBuilder(column: $table.attempts, builder: (column) => column);

  GeneratedColumn<String> get lastError =>
      $composableBuilder(column: $table.lastError, builder: (column) => column);
}

class $$OutboxPromptsTableTableManager extends RootTableManager<
    _$AppDatabase,
    $OutboxPromptsTable,
    OutboxPrompt,
    $$OutboxPromptsTableFilterComposer,
    $$OutboxPromptsTableOrderingComposer,
    $$OutboxPromptsTableAnnotationComposer,
    $$OutboxPromptsTableCreateCompanionBuilder,
    $$OutboxPromptsTableUpdateCompanionBuilder,
    (
      OutboxPrompt,
      BaseReferences<_$AppDatabase, $OutboxPromptsTable, OutboxPrompt>
    ),
    OutboxPrompt,
    PrefetchHooks Function()> {
  $$OutboxPromptsTableTableManager(_$AppDatabase db, $OutboxPromptsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$OutboxPromptsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$OutboxPromptsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$OutboxPromptsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<int> id = const Value.absent(),
            Value<String> accountId = const Value.absent(),
            Value<String> conversationId = const Value.absent(),
            Value<String> body = const Value.absent(),
            Value<String?> attachmentsJson = const Value.absent(),
            Value<DateTime> createdAt = const Value.absent(),
            Value<int> attempts = const Value.absent(),
            Value<String?> lastError = const Value.absent(),
          }) =>
              OutboxPromptsCompanion(
            id: id,
            accountId: accountId,
            conversationId: conversationId,
            body: body,
            attachmentsJson: attachmentsJson,
            createdAt: createdAt,
            attempts: attempts,
            lastError: lastError,
          ),
          createCompanionCallback: ({
            Value<int> id = const Value.absent(),
            required String accountId,
            required String conversationId,
            required String body,
            Value<String?> attachmentsJson = const Value.absent(),
            Value<DateTime> createdAt = const Value.absent(),
            Value<int> attempts = const Value.absent(),
            Value<String?> lastError = const Value.absent(),
          }) =>
              OutboxPromptsCompanion.insert(
            id: id,
            accountId: accountId,
            conversationId: conversationId,
            body: body,
            attachmentsJson: attachmentsJson,
            createdAt: createdAt,
            attempts: attempts,
            lastError: lastError,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$OutboxPromptsTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $OutboxPromptsTable,
    OutboxPrompt,
    $$OutboxPromptsTableFilterComposer,
    $$OutboxPromptsTableOrderingComposer,
    $$OutboxPromptsTableAnnotationComposer,
    $$OutboxPromptsTableCreateCompanionBuilder,
    $$OutboxPromptsTableUpdateCompanionBuilder,
    (
      OutboxPrompt,
      BaseReferences<_$AppDatabase, $OutboxPromptsTable, OutboxPrompt>
    ),
    OutboxPrompt,
    PrefetchHooks Function()>;
typedef $$LocalModelsTableCreateCompanionBuilder = LocalModelsCompanion
    Function({
  required String id,
  required String path,
  required int bytes,
  required String sha256,
  Value<String> status,
  Value<DateTime> downloadedAt,
  Value<int> rowid,
});
typedef $$LocalModelsTableUpdateCompanionBuilder = LocalModelsCompanion
    Function({
  Value<String> id,
  Value<String> path,
  Value<int> bytes,
  Value<String> sha256,
  Value<String> status,
  Value<DateTime> downloadedAt,
  Value<int> rowid,
});

class $$LocalModelsTableFilterComposer
    extends Composer<_$AppDatabase, $LocalModelsTable> {
  $$LocalModelsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get path => $composableBuilder(
      column: $table.path, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get bytes => $composableBuilder(
      column: $table.bytes, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get sha256 => $composableBuilder(
      column: $table.sha256, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get status => $composableBuilder(
      column: $table.status, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get downloadedAt => $composableBuilder(
      column: $table.downloadedAt, builder: (column) => ColumnFilters(column));
}

class $$LocalModelsTableOrderingComposer
    extends Composer<_$AppDatabase, $LocalModelsTable> {
  $$LocalModelsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get path => $composableBuilder(
      column: $table.path, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get bytes => $composableBuilder(
      column: $table.bytes, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get sha256 => $composableBuilder(
      column: $table.sha256, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get status => $composableBuilder(
      column: $table.status, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get downloadedAt => $composableBuilder(
      column: $table.downloadedAt,
      builder: (column) => ColumnOrderings(column));
}

class $$LocalModelsTableAnnotationComposer
    extends Composer<_$AppDatabase, $LocalModelsTable> {
  $$LocalModelsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get path =>
      $composableBuilder(column: $table.path, builder: (column) => column);

  GeneratedColumn<int> get bytes =>
      $composableBuilder(column: $table.bytes, builder: (column) => column);

  GeneratedColumn<String> get sha256 =>
      $composableBuilder(column: $table.sha256, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<DateTime> get downloadedAt => $composableBuilder(
      column: $table.downloadedAt, builder: (column) => column);
}

class $$LocalModelsTableTableManager extends RootTableManager<
    _$AppDatabase,
    $LocalModelsTable,
    LocalModel,
    $$LocalModelsTableFilterComposer,
    $$LocalModelsTableOrderingComposer,
    $$LocalModelsTableAnnotationComposer,
    $$LocalModelsTableCreateCompanionBuilder,
    $$LocalModelsTableUpdateCompanionBuilder,
    (LocalModel, BaseReferences<_$AppDatabase, $LocalModelsTable, LocalModel>),
    LocalModel,
    PrefetchHooks Function()> {
  $$LocalModelsTableTableManager(_$AppDatabase db, $LocalModelsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalModelsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalModelsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalModelsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> id = const Value.absent(),
            Value<String> path = const Value.absent(),
            Value<int> bytes = const Value.absent(),
            Value<String> sha256 = const Value.absent(),
            Value<String> status = const Value.absent(),
            Value<DateTime> downloadedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              LocalModelsCompanion(
            id: id,
            path: path,
            bytes: bytes,
            sha256: sha256,
            status: status,
            downloadedAt: downloadedAt,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String id,
            required String path,
            required int bytes,
            required String sha256,
            Value<String> status = const Value.absent(),
            Value<DateTime> downloadedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              LocalModelsCompanion.insert(
            id: id,
            path: path,
            bytes: bytes,
            sha256: sha256,
            status: status,
            downloadedAt: downloadedAt,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$LocalModelsTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $LocalModelsTable,
    LocalModel,
    $$LocalModelsTableFilterComposer,
    $$LocalModelsTableOrderingComposer,
    $$LocalModelsTableAnnotationComposer,
    $$LocalModelsTableCreateCompanionBuilder,
    $$LocalModelsTableUpdateCompanionBuilder,
    (LocalModel, BaseReferences<_$AppDatabase, $LocalModelsTable, LocalModel>),
    LocalModel,
    PrefetchHooks Function()>;
typedef $$OfflineProjectsTableCreateCompanionBuilder = OfflineProjectsCompanion
    Function({
  required String accountId,
  required String repoKey,
  required String rootPath,
  Value<int> fileCount,
  Value<int> bytes,
  Value<DateTime> syncedAt,
  Value<String> status,
  Value<int> rowid,
});
typedef $$OfflineProjectsTableUpdateCompanionBuilder = OfflineProjectsCompanion
    Function({
  Value<String> accountId,
  Value<String> repoKey,
  Value<String> rootPath,
  Value<int> fileCount,
  Value<int> bytes,
  Value<DateTime> syncedAt,
  Value<String> status,
  Value<int> rowid,
});

class $$OfflineProjectsTableFilterComposer
    extends Composer<_$AppDatabase, $OfflineProjectsTable> {
  $$OfflineProjectsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get repoKey => $composableBuilder(
      column: $table.repoKey, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get rootPath => $composableBuilder(
      column: $table.rootPath, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get fileCount => $composableBuilder(
      column: $table.fileCount, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get bytes => $composableBuilder(
      column: $table.bytes, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get syncedAt => $composableBuilder(
      column: $table.syncedAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get status => $composableBuilder(
      column: $table.status, builder: (column) => ColumnFilters(column));
}

class $$OfflineProjectsTableOrderingComposer
    extends Composer<_$AppDatabase, $OfflineProjectsTable> {
  $$OfflineProjectsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get repoKey => $composableBuilder(
      column: $table.repoKey, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get rootPath => $composableBuilder(
      column: $table.rootPath, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get fileCount => $composableBuilder(
      column: $table.fileCount, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get bytes => $composableBuilder(
      column: $table.bytes, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get syncedAt => $composableBuilder(
      column: $table.syncedAt, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get status => $composableBuilder(
      column: $table.status, builder: (column) => ColumnOrderings(column));
}

class $$OfflineProjectsTableAnnotationComposer
    extends Composer<_$AppDatabase, $OfflineProjectsTable> {
  $$OfflineProjectsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get repoKey =>
      $composableBuilder(column: $table.repoKey, builder: (column) => column);

  GeneratedColumn<String> get rootPath =>
      $composableBuilder(column: $table.rootPath, builder: (column) => column);

  GeneratedColumn<int> get fileCount =>
      $composableBuilder(column: $table.fileCount, builder: (column) => column);

  GeneratedColumn<int> get bytes =>
      $composableBuilder(column: $table.bytes, builder: (column) => column);

  GeneratedColumn<DateTime> get syncedAt =>
      $composableBuilder(column: $table.syncedAt, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);
}

class $$OfflineProjectsTableTableManager extends RootTableManager<
    _$AppDatabase,
    $OfflineProjectsTable,
    OfflineProject,
    $$OfflineProjectsTableFilterComposer,
    $$OfflineProjectsTableOrderingComposer,
    $$OfflineProjectsTableAnnotationComposer,
    $$OfflineProjectsTableCreateCompanionBuilder,
    $$OfflineProjectsTableUpdateCompanionBuilder,
    (
      OfflineProject,
      BaseReferences<_$AppDatabase, $OfflineProjectsTable, OfflineProject>
    ),
    OfflineProject,
    PrefetchHooks Function()> {
  $$OfflineProjectsTableTableManager(
      _$AppDatabase db, $OfflineProjectsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$OfflineProjectsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$OfflineProjectsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$OfflineProjectsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> accountId = const Value.absent(),
            Value<String> repoKey = const Value.absent(),
            Value<String> rootPath = const Value.absent(),
            Value<int> fileCount = const Value.absent(),
            Value<int> bytes = const Value.absent(),
            Value<DateTime> syncedAt = const Value.absent(),
            Value<String> status = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              OfflineProjectsCompanion(
            accountId: accountId,
            repoKey: repoKey,
            rootPath: rootPath,
            fileCount: fileCount,
            bytes: bytes,
            syncedAt: syncedAt,
            status: status,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String accountId,
            required String repoKey,
            required String rootPath,
            Value<int> fileCount = const Value.absent(),
            Value<int> bytes = const Value.absent(),
            Value<DateTime> syncedAt = const Value.absent(),
            Value<String> status = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              OfflineProjectsCompanion.insert(
            accountId: accountId,
            repoKey: repoKey,
            rootPath: rootPath,
            fileCount: fileCount,
            bytes: bytes,
            syncedAt: syncedAt,
            status: status,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$OfflineProjectsTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $OfflineProjectsTable,
    OfflineProject,
    $$OfflineProjectsTableFilterComposer,
    $$OfflineProjectsTableOrderingComposer,
    $$OfflineProjectsTableAnnotationComposer,
    $$OfflineProjectsTableCreateCompanionBuilder,
    $$OfflineProjectsTableUpdateCompanionBuilder,
    (
      OfflineProject,
      BaseReferences<_$AppDatabase, $OfflineProjectsTable, OfflineProject>
    ),
    OfflineProject,
    PrefetchHooks Function()>;
typedef $$OfflineEditReposTableCreateCompanionBuilder
    = OfflineEditReposCompanion Function({
  required String accountId,
  required String repoKey,
  required String rootPath,
  Value<String?> branch,
  Value<int> fileCount,
  Value<int> bytes,
  Value<DateTime> checkedOutAt,
  Value<String> status,
  Value<int> rowid,
});
typedef $$OfflineEditReposTableUpdateCompanionBuilder
    = OfflineEditReposCompanion Function({
  Value<String> accountId,
  Value<String> repoKey,
  Value<String> rootPath,
  Value<String?> branch,
  Value<int> fileCount,
  Value<int> bytes,
  Value<DateTime> checkedOutAt,
  Value<String> status,
  Value<int> rowid,
});

class $$OfflineEditReposTableFilterComposer
    extends Composer<_$AppDatabase, $OfflineEditReposTable> {
  $$OfflineEditReposTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get repoKey => $composableBuilder(
      column: $table.repoKey, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get rootPath => $composableBuilder(
      column: $table.rootPath, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get branch => $composableBuilder(
      column: $table.branch, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get fileCount => $composableBuilder(
      column: $table.fileCount, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get bytes => $composableBuilder(
      column: $table.bytes, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get checkedOutAt => $composableBuilder(
      column: $table.checkedOutAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get status => $composableBuilder(
      column: $table.status, builder: (column) => ColumnFilters(column));
}

class $$OfflineEditReposTableOrderingComposer
    extends Composer<_$AppDatabase, $OfflineEditReposTable> {
  $$OfflineEditReposTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get repoKey => $composableBuilder(
      column: $table.repoKey, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get rootPath => $composableBuilder(
      column: $table.rootPath, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get branch => $composableBuilder(
      column: $table.branch, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get fileCount => $composableBuilder(
      column: $table.fileCount, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get bytes => $composableBuilder(
      column: $table.bytes, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get checkedOutAt => $composableBuilder(
      column: $table.checkedOutAt,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get status => $composableBuilder(
      column: $table.status, builder: (column) => ColumnOrderings(column));
}

class $$OfflineEditReposTableAnnotationComposer
    extends Composer<_$AppDatabase, $OfflineEditReposTable> {
  $$OfflineEditReposTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get repoKey =>
      $composableBuilder(column: $table.repoKey, builder: (column) => column);

  GeneratedColumn<String> get rootPath =>
      $composableBuilder(column: $table.rootPath, builder: (column) => column);

  GeneratedColumn<String> get branch =>
      $composableBuilder(column: $table.branch, builder: (column) => column);

  GeneratedColumn<int> get fileCount =>
      $composableBuilder(column: $table.fileCount, builder: (column) => column);

  GeneratedColumn<int> get bytes =>
      $composableBuilder(column: $table.bytes, builder: (column) => column);

  GeneratedColumn<DateTime> get checkedOutAt => $composableBuilder(
      column: $table.checkedOutAt, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);
}

class $$OfflineEditReposTableTableManager extends RootTableManager<
    _$AppDatabase,
    $OfflineEditReposTable,
    OfflineEditRepo,
    $$OfflineEditReposTableFilterComposer,
    $$OfflineEditReposTableOrderingComposer,
    $$OfflineEditReposTableAnnotationComposer,
    $$OfflineEditReposTableCreateCompanionBuilder,
    $$OfflineEditReposTableUpdateCompanionBuilder,
    (
      OfflineEditRepo,
      BaseReferences<_$AppDatabase, $OfflineEditReposTable, OfflineEditRepo>
    ),
    OfflineEditRepo,
    PrefetchHooks Function()> {
  $$OfflineEditReposTableTableManager(
      _$AppDatabase db, $OfflineEditReposTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$OfflineEditReposTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$OfflineEditReposTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$OfflineEditReposTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> accountId = const Value.absent(),
            Value<String> repoKey = const Value.absent(),
            Value<String> rootPath = const Value.absent(),
            Value<String?> branch = const Value.absent(),
            Value<int> fileCount = const Value.absent(),
            Value<int> bytes = const Value.absent(),
            Value<DateTime> checkedOutAt = const Value.absent(),
            Value<String> status = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              OfflineEditReposCompanion(
            accountId: accountId,
            repoKey: repoKey,
            rootPath: rootPath,
            branch: branch,
            fileCount: fileCount,
            bytes: bytes,
            checkedOutAt: checkedOutAt,
            status: status,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String accountId,
            required String repoKey,
            required String rootPath,
            Value<String?> branch = const Value.absent(),
            Value<int> fileCount = const Value.absent(),
            Value<int> bytes = const Value.absent(),
            Value<DateTime> checkedOutAt = const Value.absent(),
            Value<String> status = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              OfflineEditReposCompanion.insert(
            accountId: accountId,
            repoKey: repoKey,
            rootPath: rootPath,
            branch: branch,
            fileCount: fileCount,
            bytes: bytes,
            checkedOutAt: checkedOutAt,
            status: status,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$OfflineEditReposTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $OfflineEditReposTable,
    OfflineEditRepo,
    $$OfflineEditReposTableFilterComposer,
    $$OfflineEditReposTableOrderingComposer,
    $$OfflineEditReposTableAnnotationComposer,
    $$OfflineEditReposTableCreateCompanionBuilder,
    $$OfflineEditReposTableUpdateCompanionBuilder,
    (
      OfflineEditRepo,
      BaseReferences<_$AppDatabase, $OfflineEditReposTable, OfflineEditRepo>
    ),
    OfflineEditRepo,
    PrefetchHooks Function()>;
typedef $$LocalConversationsTableCreateCompanionBuilder
    = LocalConversationsCompanion Function({
  required String accountId,
  required String id,
  Value<String?> repoKey,
  Value<String?> title,
  Value<String?> modelId,
  Value<DateTime> createdAt,
  Value<DateTime> updatedAt,
  Value<String?> rawJson,
  Value<int> rowid,
});
typedef $$LocalConversationsTableUpdateCompanionBuilder
    = LocalConversationsCompanion Function({
  Value<String> accountId,
  Value<String> id,
  Value<String?> repoKey,
  Value<String?> title,
  Value<String?> modelId,
  Value<DateTime> createdAt,
  Value<DateTime> updatedAt,
  Value<String?> rawJson,
  Value<int> rowid,
});

class $$LocalConversationsTableFilterComposer
    extends Composer<_$AppDatabase, $LocalConversationsTable> {
  $$LocalConversationsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get repoKey => $composableBuilder(
      column: $table.repoKey, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get title => $composableBuilder(
      column: $table.title, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get modelId => $composableBuilder(
      column: $table.modelId, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
      column: $table.createdAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
      column: $table.updatedAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get rawJson => $composableBuilder(
      column: $table.rawJson, builder: (column) => ColumnFilters(column));
}

class $$LocalConversationsTableOrderingComposer
    extends Composer<_$AppDatabase, $LocalConversationsTable> {
  $$LocalConversationsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get repoKey => $composableBuilder(
      column: $table.repoKey, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get title => $composableBuilder(
      column: $table.title, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get modelId => $composableBuilder(
      column: $table.modelId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
      column: $table.createdAt, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
      column: $table.updatedAt, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get rawJson => $composableBuilder(
      column: $table.rawJson, builder: (column) => ColumnOrderings(column));
}

class $$LocalConversationsTableAnnotationComposer
    extends Composer<_$AppDatabase, $LocalConversationsTable> {
  $$LocalConversationsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get repoKey =>
      $composableBuilder(column: $table.repoKey, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get modelId =>
      $composableBuilder(column: $table.modelId, builder: (column) => column);

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);

  GeneratedColumn<String> get rawJson =>
      $composableBuilder(column: $table.rawJson, builder: (column) => column);
}

class $$LocalConversationsTableTableManager extends RootTableManager<
    _$AppDatabase,
    $LocalConversationsTable,
    LocalConversation,
    $$LocalConversationsTableFilterComposer,
    $$LocalConversationsTableOrderingComposer,
    $$LocalConversationsTableAnnotationComposer,
    $$LocalConversationsTableCreateCompanionBuilder,
    $$LocalConversationsTableUpdateCompanionBuilder,
    (
      LocalConversation,
      BaseReferences<_$AppDatabase, $LocalConversationsTable, LocalConversation>
    ),
    LocalConversation,
    PrefetchHooks Function()> {
  $$LocalConversationsTableTableManager(
      _$AppDatabase db, $LocalConversationsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalConversationsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalConversationsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalConversationsTableAnnotationComposer(
                  $db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> accountId = const Value.absent(),
            Value<String> id = const Value.absent(),
            Value<String?> repoKey = const Value.absent(),
            Value<String?> title = const Value.absent(),
            Value<String?> modelId = const Value.absent(),
            Value<DateTime> createdAt = const Value.absent(),
            Value<DateTime> updatedAt = const Value.absent(),
            Value<String?> rawJson = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              LocalConversationsCompanion(
            accountId: accountId,
            id: id,
            repoKey: repoKey,
            title: title,
            modelId: modelId,
            createdAt: createdAt,
            updatedAt: updatedAt,
            rawJson: rawJson,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String accountId,
            required String id,
            Value<String?> repoKey = const Value.absent(),
            Value<String?> title = const Value.absent(),
            Value<String?> modelId = const Value.absent(),
            Value<DateTime> createdAt = const Value.absent(),
            Value<DateTime> updatedAt = const Value.absent(),
            Value<String?> rawJson = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              LocalConversationsCompanion.insert(
            accountId: accountId,
            id: id,
            repoKey: repoKey,
            title: title,
            modelId: modelId,
            createdAt: createdAt,
            updatedAt: updatedAt,
            rawJson: rawJson,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$LocalConversationsTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $LocalConversationsTable,
    LocalConversation,
    $$LocalConversationsTableFilterComposer,
    $$LocalConversationsTableOrderingComposer,
    $$LocalConversationsTableAnnotationComposer,
    $$LocalConversationsTableCreateCompanionBuilder,
    $$LocalConversationsTableUpdateCompanionBuilder,
    (
      LocalConversation,
      BaseReferences<_$AppDatabase, $LocalConversationsTable, LocalConversation>
    ),
    LocalConversation,
    PrefetchHooks Function()>;
typedef $$LocalEventsTableCreateCompanionBuilder = LocalEventsCompanion
    Function({
  required String accountId,
  required String conversationId,
  required String eventId,
  required int seq,
  required String role,
  required String content,
  Value<DateTime> createdAt,
  Value<int> rowid,
});
typedef $$LocalEventsTableUpdateCompanionBuilder = LocalEventsCompanion
    Function({
  Value<String> accountId,
  Value<String> conversationId,
  Value<String> eventId,
  Value<int> seq,
  Value<String> role,
  Value<String> content,
  Value<DateTime> createdAt,
  Value<int> rowid,
});

class $$LocalEventsTableFilterComposer
    extends Composer<_$AppDatabase, $LocalEventsTable> {
  $$LocalEventsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get conversationId => $composableBuilder(
      column: $table.conversationId,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get eventId => $composableBuilder(
      column: $table.eventId, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get seq => $composableBuilder(
      column: $table.seq, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get role => $composableBuilder(
      column: $table.role, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get content => $composableBuilder(
      column: $table.content, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get createdAt => $composableBuilder(
      column: $table.createdAt, builder: (column) => ColumnFilters(column));
}

class $$LocalEventsTableOrderingComposer
    extends Composer<_$AppDatabase, $LocalEventsTable> {
  $$LocalEventsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get conversationId => $composableBuilder(
      column: $table.conversationId,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get eventId => $composableBuilder(
      column: $table.eventId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get seq => $composableBuilder(
      column: $table.seq, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get role => $composableBuilder(
      column: $table.role, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get content => $composableBuilder(
      column: $table.content, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get createdAt => $composableBuilder(
      column: $table.createdAt, builder: (column) => ColumnOrderings(column));
}

class $$LocalEventsTableAnnotationComposer
    extends Composer<_$AppDatabase, $LocalEventsTable> {
  $$LocalEventsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get conversationId => $composableBuilder(
      column: $table.conversationId, builder: (column) => column);

  GeneratedColumn<String> get eventId =>
      $composableBuilder(column: $table.eventId, builder: (column) => column);

  GeneratedColumn<int> get seq =>
      $composableBuilder(column: $table.seq, builder: (column) => column);

  GeneratedColumn<String> get role =>
      $composableBuilder(column: $table.role, builder: (column) => column);

  GeneratedColumn<String> get content =>
      $composableBuilder(column: $table.content, builder: (column) => column);

  GeneratedColumn<DateTime> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);
}

class $$LocalEventsTableTableManager extends RootTableManager<
    _$AppDatabase,
    $LocalEventsTable,
    LocalEvent,
    $$LocalEventsTableFilterComposer,
    $$LocalEventsTableOrderingComposer,
    $$LocalEventsTableAnnotationComposer,
    $$LocalEventsTableCreateCompanionBuilder,
    $$LocalEventsTableUpdateCompanionBuilder,
    (LocalEvent, BaseReferences<_$AppDatabase, $LocalEventsTable, LocalEvent>),
    LocalEvent,
    PrefetchHooks Function()> {
  $$LocalEventsTableTableManager(_$AppDatabase db, $LocalEventsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$LocalEventsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$LocalEventsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$LocalEventsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> accountId = const Value.absent(),
            Value<String> conversationId = const Value.absent(),
            Value<String> eventId = const Value.absent(),
            Value<int> seq = const Value.absent(),
            Value<String> role = const Value.absent(),
            Value<String> content = const Value.absent(),
            Value<DateTime> createdAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              LocalEventsCompanion(
            accountId: accountId,
            conversationId: conversationId,
            eventId: eventId,
            seq: seq,
            role: role,
            content: content,
            createdAt: createdAt,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String accountId,
            required String conversationId,
            required String eventId,
            required int seq,
            required String role,
            required String content,
            Value<DateTime> createdAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              LocalEventsCompanion.insert(
            accountId: accountId,
            conversationId: conversationId,
            eventId: eventId,
            seq: seq,
            role: role,
            content: content,
            createdAt: createdAt,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$LocalEventsTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $LocalEventsTable,
    LocalEvent,
    $$LocalEventsTableFilterComposer,
    $$LocalEventsTableOrderingComposer,
    $$LocalEventsTableAnnotationComposer,
    $$LocalEventsTableCreateCompanionBuilder,
    $$LocalEventsTableUpdateCompanionBuilder,
    (LocalEvent, BaseReferences<_$AppDatabase, $LocalEventsTable, LocalEvent>),
    LocalEvent,
    PrefetchHooks Function()>;
typedef $$IdeChatCacheTableCreateCompanionBuilder = IdeChatCacheCompanion
    Function({
  required String id,
  required String accountId,
  Value<String?> title,
  Value<String?> repoKey,
  required String transcriptJson,
  required DateTime updatedAt,
  required DateTime cachedAt,
  Value<int> rowid,
});
typedef $$IdeChatCacheTableUpdateCompanionBuilder = IdeChatCacheCompanion
    Function({
  Value<String> id,
  Value<String> accountId,
  Value<String?> title,
  Value<String?> repoKey,
  Value<String> transcriptJson,
  Value<DateTime> updatedAt,
  Value<DateTime> cachedAt,
  Value<int> rowid,
});

class $$IdeChatCacheTableFilterComposer
    extends Composer<_$AppDatabase, $IdeChatCacheTable> {
  $$IdeChatCacheTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get title => $composableBuilder(
      column: $table.title, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get repoKey => $composableBuilder(
      column: $table.repoKey, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get transcriptJson => $composableBuilder(
      column: $table.transcriptJson,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get updatedAt => $composableBuilder(
      column: $table.updatedAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get cachedAt => $composableBuilder(
      column: $table.cachedAt, builder: (column) => ColumnFilters(column));
}

class $$IdeChatCacheTableOrderingComposer
    extends Composer<_$AppDatabase, $IdeChatCacheTable> {
  $$IdeChatCacheTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get title => $composableBuilder(
      column: $table.title, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get repoKey => $composableBuilder(
      column: $table.repoKey, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get transcriptJson => $composableBuilder(
      column: $table.transcriptJson,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get updatedAt => $composableBuilder(
      column: $table.updatedAt, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get cachedAt => $composableBuilder(
      column: $table.cachedAt, builder: (column) => ColumnOrderings(column));
}

class $$IdeChatCacheTableAnnotationComposer
    extends Composer<_$AppDatabase, $IdeChatCacheTable> {
  $$IdeChatCacheTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get title =>
      $composableBuilder(column: $table.title, builder: (column) => column);

  GeneratedColumn<String> get repoKey =>
      $composableBuilder(column: $table.repoKey, builder: (column) => column);

  GeneratedColumn<String> get transcriptJson => $composableBuilder(
      column: $table.transcriptJson, builder: (column) => column);

  GeneratedColumn<DateTime> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);

  GeneratedColumn<DateTime> get cachedAt =>
      $composableBuilder(column: $table.cachedAt, builder: (column) => column);
}

class $$IdeChatCacheTableTableManager extends RootTableManager<
    _$AppDatabase,
    $IdeChatCacheTable,
    IdeChatCacheData,
    $$IdeChatCacheTableFilterComposer,
    $$IdeChatCacheTableOrderingComposer,
    $$IdeChatCacheTableAnnotationComposer,
    $$IdeChatCacheTableCreateCompanionBuilder,
    $$IdeChatCacheTableUpdateCompanionBuilder,
    (
      IdeChatCacheData,
      BaseReferences<_$AppDatabase, $IdeChatCacheTable, IdeChatCacheData>
    ),
    IdeChatCacheData,
    PrefetchHooks Function()> {
  $$IdeChatCacheTableTableManager(_$AppDatabase db, $IdeChatCacheTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$IdeChatCacheTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$IdeChatCacheTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$IdeChatCacheTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> id = const Value.absent(),
            Value<String> accountId = const Value.absent(),
            Value<String?> title = const Value.absent(),
            Value<String?> repoKey = const Value.absent(),
            Value<String> transcriptJson = const Value.absent(),
            Value<DateTime> updatedAt = const Value.absent(),
            Value<DateTime> cachedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              IdeChatCacheCompanion(
            id: id,
            accountId: accountId,
            title: title,
            repoKey: repoKey,
            transcriptJson: transcriptJson,
            updatedAt: updatedAt,
            cachedAt: cachedAt,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String id,
            required String accountId,
            Value<String?> title = const Value.absent(),
            Value<String?> repoKey = const Value.absent(),
            required String transcriptJson,
            required DateTime updatedAt,
            required DateTime cachedAt,
            Value<int> rowid = const Value.absent(),
          }) =>
              IdeChatCacheCompanion.insert(
            id: id,
            accountId: accountId,
            title: title,
            repoKey: repoKey,
            transcriptJson: transcriptJson,
            updatedAt: updatedAt,
            cachedAt: cachedAt,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$IdeChatCacheTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $IdeChatCacheTable,
    IdeChatCacheData,
    $$IdeChatCacheTableFilterComposer,
    $$IdeChatCacheTableOrderingComposer,
    $$IdeChatCacheTableAnnotationComposer,
    $$IdeChatCacheTableCreateCompanionBuilder,
    $$IdeChatCacheTableUpdateCompanionBuilder,
    (
      IdeChatCacheData,
      BaseReferences<_$AppDatabase, $IdeChatCacheTable, IdeChatCacheData>
    ),
    IdeChatCacheData,
    PrefetchHooks Function()>;
typedef $$InstalledTargetsTableCreateCompanionBuilder
    = InstalledTargetsCompanion Function({
  required String accountId,
  required String repoFullName,
  required String target,
  Value<String?> slug,
  Value<String?> url,
  Value<String?> packageId,
  Value<DateTime?> lastDeployedAt,
  Value<DateTime?> expiresAt,
  Value<String> status,
  Value<int> rowid,
});
typedef $$InstalledTargetsTableUpdateCompanionBuilder
    = InstalledTargetsCompanion Function({
  Value<String> accountId,
  Value<String> repoFullName,
  Value<String> target,
  Value<String?> slug,
  Value<String?> url,
  Value<String?> packageId,
  Value<DateTime?> lastDeployedAt,
  Value<DateTime?> expiresAt,
  Value<String> status,
  Value<int> rowid,
});

class $$InstalledTargetsTableFilterComposer
    extends Composer<_$AppDatabase, $InstalledTargetsTable> {
  $$InstalledTargetsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get repoFullName => $composableBuilder(
      column: $table.repoFullName, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get target => $composableBuilder(
      column: $table.target, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get slug => $composableBuilder(
      column: $table.slug, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get url => $composableBuilder(
      column: $table.url, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get packageId => $composableBuilder(
      column: $table.packageId, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get lastDeployedAt => $composableBuilder(
      column: $table.lastDeployedAt,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get expiresAt => $composableBuilder(
      column: $table.expiresAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get status => $composableBuilder(
      column: $table.status, builder: (column) => ColumnFilters(column));
}

class $$InstalledTargetsTableOrderingComposer
    extends Composer<_$AppDatabase, $InstalledTargetsTable> {
  $$InstalledTargetsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get repoFullName => $composableBuilder(
      column: $table.repoFullName,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get target => $composableBuilder(
      column: $table.target, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get slug => $composableBuilder(
      column: $table.slug, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get url => $composableBuilder(
      column: $table.url, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get packageId => $composableBuilder(
      column: $table.packageId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get lastDeployedAt => $composableBuilder(
      column: $table.lastDeployedAt,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get expiresAt => $composableBuilder(
      column: $table.expiresAt, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get status => $composableBuilder(
      column: $table.status, builder: (column) => ColumnOrderings(column));
}

class $$InstalledTargetsTableAnnotationComposer
    extends Composer<_$AppDatabase, $InstalledTargetsTable> {
  $$InstalledTargetsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get repoFullName => $composableBuilder(
      column: $table.repoFullName, builder: (column) => column);

  GeneratedColumn<String> get target =>
      $composableBuilder(column: $table.target, builder: (column) => column);

  GeneratedColumn<String> get slug =>
      $composableBuilder(column: $table.slug, builder: (column) => column);

  GeneratedColumn<String> get url =>
      $composableBuilder(column: $table.url, builder: (column) => column);

  GeneratedColumn<String> get packageId =>
      $composableBuilder(column: $table.packageId, builder: (column) => column);

  GeneratedColumn<DateTime> get lastDeployedAt => $composableBuilder(
      column: $table.lastDeployedAt, builder: (column) => column);

  GeneratedColumn<DateTime> get expiresAt =>
      $composableBuilder(column: $table.expiresAt, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);
}

class $$InstalledTargetsTableTableManager extends RootTableManager<
    _$AppDatabase,
    $InstalledTargetsTable,
    InstalledTarget,
    $$InstalledTargetsTableFilterComposer,
    $$InstalledTargetsTableOrderingComposer,
    $$InstalledTargetsTableAnnotationComposer,
    $$InstalledTargetsTableCreateCompanionBuilder,
    $$InstalledTargetsTableUpdateCompanionBuilder,
    (
      InstalledTarget,
      BaseReferences<_$AppDatabase, $InstalledTargetsTable, InstalledTarget>
    ),
    InstalledTarget,
    PrefetchHooks Function()> {
  $$InstalledTargetsTableTableManager(
      _$AppDatabase db, $InstalledTargetsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$InstalledTargetsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$InstalledTargetsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$InstalledTargetsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> accountId = const Value.absent(),
            Value<String> repoFullName = const Value.absent(),
            Value<String> target = const Value.absent(),
            Value<String?> slug = const Value.absent(),
            Value<String?> url = const Value.absent(),
            Value<String?> packageId = const Value.absent(),
            Value<DateTime?> lastDeployedAt = const Value.absent(),
            Value<DateTime?> expiresAt = const Value.absent(),
            Value<String> status = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              InstalledTargetsCompanion(
            accountId: accountId,
            repoFullName: repoFullName,
            target: target,
            slug: slug,
            url: url,
            packageId: packageId,
            lastDeployedAt: lastDeployedAt,
            expiresAt: expiresAt,
            status: status,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String accountId,
            required String repoFullName,
            required String target,
            Value<String?> slug = const Value.absent(),
            Value<String?> url = const Value.absent(),
            Value<String?> packageId = const Value.absent(),
            Value<DateTime?> lastDeployedAt = const Value.absent(),
            Value<DateTime?> expiresAt = const Value.absent(),
            Value<String> status = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              InstalledTargetsCompanion.insert(
            accountId: accountId,
            repoFullName: repoFullName,
            target: target,
            slug: slug,
            url: url,
            packageId: packageId,
            lastDeployedAt: lastDeployedAt,
            expiresAt: expiresAt,
            status: status,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$InstalledTargetsTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $InstalledTargetsTable,
    InstalledTarget,
    $$InstalledTargetsTableFilterComposer,
    $$InstalledTargetsTableOrderingComposer,
    $$InstalledTargetsTableAnnotationComposer,
    $$InstalledTargetsTableCreateCompanionBuilder,
    $$InstalledTargetsTableUpdateCompanionBuilder,
    (
      InstalledTarget,
      BaseReferences<_$AppDatabase, $InstalledTargetsTable, InstalledTarget>
    ),
    InstalledTarget,
    PrefetchHooks Function()>;
typedef $$BackgroundJobsTableCreateCompanionBuilder = BackgroundJobsCompanion
    Function({
  required String accountId,
  required String jobId,
  required String kind,
  required String repoFullName,
  required String gitProvider,
  Value<String?> ref,
  Value<String?> moduleDir,
  required DateTime startedAt,
  Value<String> status,
  Value<String?> url,
  Value<String?> errorReason,
  Value<DateTime?> completedAt,
  Value<int> rowid,
});
typedef $$BackgroundJobsTableUpdateCompanionBuilder = BackgroundJobsCompanion
    Function({
  Value<String> accountId,
  Value<String> jobId,
  Value<String> kind,
  Value<String> repoFullName,
  Value<String> gitProvider,
  Value<String?> ref,
  Value<String?> moduleDir,
  Value<DateTime> startedAt,
  Value<String> status,
  Value<String?> url,
  Value<String?> errorReason,
  Value<DateTime?> completedAt,
  Value<int> rowid,
});

class $$BackgroundJobsTableFilterComposer
    extends Composer<_$AppDatabase, $BackgroundJobsTable> {
  $$BackgroundJobsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get jobId => $composableBuilder(
      column: $table.jobId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get kind => $composableBuilder(
      column: $table.kind, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get repoFullName => $composableBuilder(
      column: $table.repoFullName, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get gitProvider => $composableBuilder(
      column: $table.gitProvider, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get ref => $composableBuilder(
      column: $table.ref, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get moduleDir => $composableBuilder(
      column: $table.moduleDir, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get startedAt => $composableBuilder(
      column: $table.startedAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get status => $composableBuilder(
      column: $table.status, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get url => $composableBuilder(
      column: $table.url, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get errorReason => $composableBuilder(
      column: $table.errorReason, builder: (column) => ColumnFilters(column));

  ColumnFilters<DateTime> get completedAt => $composableBuilder(
      column: $table.completedAt, builder: (column) => ColumnFilters(column));
}

class $$BackgroundJobsTableOrderingComposer
    extends Composer<_$AppDatabase, $BackgroundJobsTable> {
  $$BackgroundJobsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get accountId => $composableBuilder(
      column: $table.accountId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get jobId => $composableBuilder(
      column: $table.jobId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get kind => $composableBuilder(
      column: $table.kind, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get repoFullName => $composableBuilder(
      column: $table.repoFullName,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get gitProvider => $composableBuilder(
      column: $table.gitProvider, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get ref => $composableBuilder(
      column: $table.ref, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get moduleDir => $composableBuilder(
      column: $table.moduleDir, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get startedAt => $composableBuilder(
      column: $table.startedAt, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get status => $composableBuilder(
      column: $table.status, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get url => $composableBuilder(
      column: $table.url, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get errorReason => $composableBuilder(
      column: $table.errorReason, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<DateTime> get completedAt => $composableBuilder(
      column: $table.completedAt, builder: (column) => ColumnOrderings(column));
}

class $$BackgroundJobsTableAnnotationComposer
    extends Composer<_$AppDatabase, $BackgroundJobsTable> {
  $$BackgroundJobsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get accountId =>
      $composableBuilder(column: $table.accountId, builder: (column) => column);

  GeneratedColumn<String> get jobId =>
      $composableBuilder(column: $table.jobId, builder: (column) => column);

  GeneratedColumn<String> get kind =>
      $composableBuilder(column: $table.kind, builder: (column) => column);

  GeneratedColumn<String> get repoFullName => $composableBuilder(
      column: $table.repoFullName, builder: (column) => column);

  GeneratedColumn<String> get gitProvider => $composableBuilder(
      column: $table.gitProvider, builder: (column) => column);

  GeneratedColumn<String> get ref =>
      $composableBuilder(column: $table.ref, builder: (column) => column);

  GeneratedColumn<String> get moduleDir =>
      $composableBuilder(column: $table.moduleDir, builder: (column) => column);

  GeneratedColumn<DateTime> get startedAt =>
      $composableBuilder(column: $table.startedAt, builder: (column) => column);

  GeneratedColumn<String> get status =>
      $composableBuilder(column: $table.status, builder: (column) => column);

  GeneratedColumn<String> get url =>
      $composableBuilder(column: $table.url, builder: (column) => column);

  GeneratedColumn<String> get errorReason => $composableBuilder(
      column: $table.errorReason, builder: (column) => column);

  GeneratedColumn<DateTime> get completedAt => $composableBuilder(
      column: $table.completedAt, builder: (column) => column);
}

class $$BackgroundJobsTableTableManager extends RootTableManager<
    _$AppDatabase,
    $BackgroundJobsTable,
    BackgroundJob,
    $$BackgroundJobsTableFilterComposer,
    $$BackgroundJobsTableOrderingComposer,
    $$BackgroundJobsTableAnnotationComposer,
    $$BackgroundJobsTableCreateCompanionBuilder,
    $$BackgroundJobsTableUpdateCompanionBuilder,
    (
      BackgroundJob,
      BaseReferences<_$AppDatabase, $BackgroundJobsTable, BackgroundJob>
    ),
    BackgroundJob,
    PrefetchHooks Function()> {
  $$BackgroundJobsTableTableManager(
      _$AppDatabase db, $BackgroundJobsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$BackgroundJobsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$BackgroundJobsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$BackgroundJobsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> accountId = const Value.absent(),
            Value<String> jobId = const Value.absent(),
            Value<String> kind = const Value.absent(),
            Value<String> repoFullName = const Value.absent(),
            Value<String> gitProvider = const Value.absent(),
            Value<String?> ref = const Value.absent(),
            Value<String?> moduleDir = const Value.absent(),
            Value<DateTime> startedAt = const Value.absent(),
            Value<String> status = const Value.absent(),
            Value<String?> url = const Value.absent(),
            Value<String?> errorReason = const Value.absent(),
            Value<DateTime?> completedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              BackgroundJobsCompanion(
            accountId: accountId,
            jobId: jobId,
            kind: kind,
            repoFullName: repoFullName,
            gitProvider: gitProvider,
            ref: ref,
            moduleDir: moduleDir,
            startedAt: startedAt,
            status: status,
            url: url,
            errorReason: errorReason,
            completedAt: completedAt,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String accountId,
            required String jobId,
            required String kind,
            required String repoFullName,
            required String gitProvider,
            Value<String?> ref = const Value.absent(),
            Value<String?> moduleDir = const Value.absent(),
            required DateTime startedAt,
            Value<String> status = const Value.absent(),
            Value<String?> url = const Value.absent(),
            Value<String?> errorReason = const Value.absent(),
            Value<DateTime?> completedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              BackgroundJobsCompanion.insert(
            accountId: accountId,
            jobId: jobId,
            kind: kind,
            repoFullName: repoFullName,
            gitProvider: gitProvider,
            ref: ref,
            moduleDir: moduleDir,
            startedAt: startedAt,
            status: status,
            url: url,
            errorReason: errorReason,
            completedAt: completedAt,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (e.readTable(table), BaseReferences(db, table, e)))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$BackgroundJobsTableProcessedTableManager = ProcessedTableManager<
    _$AppDatabase,
    $BackgroundJobsTable,
    BackgroundJob,
    $$BackgroundJobsTableFilterComposer,
    $$BackgroundJobsTableOrderingComposer,
    $$BackgroundJobsTableAnnotationComposer,
    $$BackgroundJobsTableCreateCompanionBuilder,
    $$BackgroundJobsTableUpdateCompanionBuilder,
    (
      BackgroundJob,
      BaseReferences<_$AppDatabase, $BackgroundJobsTable, BackgroundJob>
    ),
    BackgroundJob,
    PrefetchHooks Function()>;

class $AppDatabaseManager {
  final _$AppDatabase _db;
  $AppDatabaseManager(this._db);
  $$CacheMetaTableTableManager get cacheMeta =>
      $$CacheMetaTableTableManager(_db, _db.cacheMeta);
  $$CacheConversationsTableTableManager get cacheConversations =>
      $$CacheConversationsTableTableManager(_db, _db.cacheConversations);
  $$CacheRepositoriesTableTableManager get cacheRepositories =>
      $$CacheRepositoriesTableTableManager(_db, _db.cacheRepositories);
  $$CacheEventsTableTableManager get cacheEvents =>
      $$CacheEventsTableTableManager(_db, _db.cacheEvents);
  $$CacheProfilesTableTableManager get cacheProfiles =>
      $$CacheProfilesTableTableManager(_db, _db.cacheProfiles);
  $$CacheActiveProfileTableTableManager get cacheActiveProfile =>
      $$CacheActiveProfileTableTableManager(_db, _db.cacheActiveProfile);
  $$CacheSettingsTableTableManager get cacheSettings =>
      $$CacheSettingsTableTableManager(_db, _db.cacheSettings);
  $$OutboxPromptsTableTableManager get outboxPrompts =>
      $$OutboxPromptsTableTableManager(_db, _db.outboxPrompts);
  $$LocalModelsTableTableManager get localModels =>
      $$LocalModelsTableTableManager(_db, _db.localModels);
  $$OfflineProjectsTableTableManager get offlineProjects =>
      $$OfflineProjectsTableTableManager(_db, _db.offlineProjects);
  $$OfflineEditReposTableTableManager get offlineEditRepos =>
      $$OfflineEditReposTableTableManager(_db, _db.offlineEditRepos);
  $$LocalConversationsTableTableManager get localConversations =>
      $$LocalConversationsTableTableManager(_db, _db.localConversations);
  $$LocalEventsTableTableManager get localEvents =>
      $$LocalEventsTableTableManager(_db, _db.localEvents);
  $$IdeChatCacheTableTableManager get ideChatCache =>
      $$IdeChatCacheTableTableManager(_db, _db.ideChatCache);
  $$InstalledTargetsTableTableManager get installedTargets =>
      $$InstalledTargetsTableTableManager(_db, _db.installedTargets);
  $$BackgroundJobsTableTableManager get backgroundJobs =>
      $$BackgroundJobsTableTableManager(_db, _db.backgroundJobs);
}

mixin _$ConversationsDaoMixin on DatabaseAccessor<AppDatabase> {
  $CacheConversationsTable get cacheConversations =>
      attachedDatabase.cacheConversations;
}
mixin _$RepositoriesDaoMixin on DatabaseAccessor<AppDatabase> {
  $CacheRepositoriesTable get cacheRepositories =>
      attachedDatabase.cacheRepositories;
}
mixin _$EventsDaoMixin on DatabaseAccessor<AppDatabase> {
  $CacheEventsTable get cacheEvents => attachedDatabase.cacheEvents;
}
mixin _$ProfilesDaoMixin on DatabaseAccessor<AppDatabase> {
  $CacheProfilesTable get cacheProfiles => attachedDatabase.cacheProfiles;
  $CacheActiveProfileTable get cacheActiveProfile =>
      attachedDatabase.cacheActiveProfile;
}
mixin _$SettingsDaoMixin on DatabaseAccessor<AppDatabase> {
  $CacheSettingsTable get cacheSettings => attachedDatabase.cacheSettings;
}
mixin _$OutboxDaoMixin on DatabaseAccessor<AppDatabase> {
  $OutboxPromptsTable get outboxPrompts => attachedDatabase.outboxPrompts;
}
mixin _$LocalModelsDaoMixin on DatabaseAccessor<AppDatabase> {
  $LocalModelsTable get localModels => attachedDatabase.localModels;
}
mixin _$OfflineProjectsDaoMixin on DatabaseAccessor<AppDatabase> {
  $OfflineProjectsTable get offlineProjects => attachedDatabase.offlineProjects;
}
mixin _$OfflineEditReposDaoMixin on DatabaseAccessor<AppDatabase> {
  $OfflineEditReposTable get offlineEditRepos =>
      attachedDatabase.offlineEditRepos;
}
mixin _$LocalConversationsDaoMixin on DatabaseAccessor<AppDatabase> {
  $LocalConversationsTable get localConversations =>
      attachedDatabase.localConversations;
}
mixin _$LocalEventsDaoMixin on DatabaseAccessor<AppDatabase> {
  $LocalEventsTable get localEvents => attachedDatabase.localEvents;
}
mixin _$InstalledTargetsDaoMixin on DatabaseAccessor<AppDatabase> {
  $InstalledTargetsTable get installedTargets =>
      attachedDatabase.installedTargets;
}
mixin _$BackgroundJobsDaoMixin on DatabaseAccessor<AppDatabase> {
  $BackgroundJobsTable get backgroundJobs => attachedDatabase.backgroundJobs;
}
mixin _$IdeChatCacheDaoMixin on DatabaseAccessor<AppDatabase> {
  $IdeChatCacheTable get ideChatCache => attachedDatabase.ideChatCache;
}
