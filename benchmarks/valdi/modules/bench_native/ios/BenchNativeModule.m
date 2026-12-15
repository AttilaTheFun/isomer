// The Valdi apps' native module on iOS (src/BenchNative.d.ts): the canned
// database's queries, the same SQL as every framework's contacts app
// (benchmarks/README.md), on the system's SQLite, and the bench host's
// calls. The bench host is installed as the module's code loads, before the
// app's first event.

#import <Foundation/Foundation.h>
#import <SCCBenchNativeTypes/SCCBenchNativeTypes.h>
#import <sqlite3.h>

#import "valdi_core/SCValdiModuleFactoryRegistry.h"
#import "modules/bench_native/BenchHost-Swift.h"

static sqlite3 *BenchDatabase(void) {
  static sqlite3 *database;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSString *path = [NSBundle.mainBundle pathForResource:@"contacts" ofType:@"sqlite"];
    sqlite3_open_v2(path.fileSystemRepresentation, &database, SQLITE_OPEN_READONLY, NULL);
  });
  return database;
}

static NSString *BenchText(sqlite3_stmt *statement, int column) {
  const unsigned char *text = sqlite3_column_text(statement, column);
  return text ? [NSString stringWithUTF8String:(const char *)text] : @"";
}

/// The statement's rows, each made by `row`, with `prefix` bound to ?1.
static NSArray *BenchQuery(const char *sql, NSString *argument, id (^row)(sqlite3_stmt *)) {
  sqlite3_stmt *statement = NULL;
  NSMutableArray *rows = [NSMutableArray array];
  if (sqlite3_prepare_v2(BenchDatabase(), sql, -1, &statement, NULL) != SQLITE_OK) return rows;
  sqlite3_bind_text(statement, 1, argument.UTF8String, -1, SQLITE_TRANSIENT);
  while (sqlite3_step(statement) == SQLITE_ROW) [rows addObject:row(statement)];
  sqlite3_finalize(statement);
  return rows;
}

@interface SCCBenchNativeBenchNativeModuleImpl : NSObject <SCCBenchNativeBenchNativeModule>
@end

@implementation SCCBenchNativeBenchNativeModuleImpl

// The bench host watches every window's touches from the app's first run
// loop turn (the factory's +load is VALDI_REGISTER_MODULE's).
+ (void)load {
  dispatch_async(dispatch_get_main_queue(), ^{
    [BenchHost.shared install];
  });
}

- (NSArray<SCCBenchNativeContactRow *> *)contactsWithPrefix:(NSString *)prefix {
  return BenchQuery(
      "SELECT id, full_name AS name, company FROM contacts "
      "WHERE ?1 = '' OR first_name LIKE ?1 || '%' OR last_name LIKE ?1 || '%' OR full_name LIKE ?1 || '%' "
      "ORDER BY last_name COLLATE NOCASE, first_name COLLATE NOCASE",
      prefix, ^id(sqlite3_stmt *statement) {
        return [[SCCBenchNativeContactRow alloc] initWithId2:(double)sqlite3_column_int64(statement, 0)
                                                      name:BenchText(statement, 1)
                                                   company:BenchText(statement, 2)];
      });
}

- (NSArray<NSString *> *)suggestionsWithPrefix:(NSString *)prefix {
  if (prefix.length == 0) return @[];
  return BenchQuery(
      "SELECT DISTINCT full_name FROM contacts WHERE full_name LIKE ?1 || '%' "
      "ORDER BY full_name COLLATE NOCASE LIMIT 5",
      prefix, ^id(sqlite3_stmt *statement) { return BenchText(statement, 0); });
}

- (SCCBenchNativeContactCard *)detailWithId2:(double)id2 {
  NSString *key = [NSString stringWithFormat:@"%lld", (long long)id2];
  return BenchQuery(
      "SELECT full_name, phone, email, company, city FROM contacts WHERE id = ?1", key,
      ^id(sqlite3_stmt *statement) {
        return [[SCCBenchNativeContactCard alloc] initWithName:BenchText(statement, 0)
                                                         phone:BenchText(statement, 1)
                                                         email:BenchText(statement, 2)
                                                       company:BenchText(statement, 3)
                                                          city:BenchText(statement, 4)];
      }).firstObject;
}

- (void)contentReady {
  [BenchHost.shared contentReady];
}

- (void)beginWithKind:(NSString *)kind {
  [BenchHost.shared begin:kind];
}

- (void)changedWithKind:(NSString *)kind {
  [BenchHost.shared changed:kind];
}

@end

@interface SCCBenchNativeBenchNativeModuleFactoryImpl : SCCBenchNativeBenchNativeModuleFactory
@end

@implementation SCCBenchNativeBenchNativeModuleFactoryImpl

VALDI_REGISTER_MODULE()  // (its +load registers the factory)

- (id<SCCBenchNativeBenchNativeModule>)onLoadModule {
  return [SCCBenchNativeBenchNativeModuleImpl new];
}

@end
