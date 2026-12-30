import Foundation
import SQLite3
import Synchronization
import Testing
@testable import HelperCore

@Suite struct DatabaseCareTests {
    private typealias Care = DatabaseCare
    private final class Fixture {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        var url: URL { folder.appending(path: "helper.sqlite") }
        func file(_ suffix: String) -> URL { URL(fileURLWithPath: url.path + suffix) }
        init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try sql("""
                PRAGMA page_size=4096;
                CREATE TABLE items(id INTEGER PRIMARY KEY, payload BLOB);
                WITH RECURSIVE n(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM n WHERE x<3000)
                  INSERT INTO items SELECT x,zeroblob(900) FROM n;
                CREATE TABLE pairs(a INTEGER,b TEXT,PRIMARY KEY(a,b)) WITHOUT ROWID;
                INSERT INTO pairs VALUES(1,'one'),(2,'two');
                CREATE TABLE notes(id INTEGER PRIMARY KEY AUTOINCREMENT, body TEXT);
                INSERT INTO notes VALUES(3,'three'),(40,'gone');
                DELETE FROM notes WHERE id=40;
                CREATE INDEX notes_body ON notes(body);
                CREATE TRIGGER forget AFTER DELETE ON notes BEGIN DELETE FROM pairs WHERE a=old.id; END;
                CREATE VIRTUAL TABLE history_fts USING fts5(body);
                INSERT INTO history_fts(rowid,body) VALUES(7,'seven'),(8,'eight');
                CREATE TABLE history_files(path TEXT PRIMARY KEY,complete INTEGER,state BLOB);
                INSERT INTO history_files VALUES('made-up',1,x'01');
                """)
        }
        deinit { try? FileManager.default.removeItem(at: folder) }
        @discardableResult func sql(_ sql: String, _ suffix: String = "") throws -> Int {
            var db: OpaquePointer?, s: OpaquePointer?
            defer { sqlite3_finalize(s); sqlite3_close(db) }
            guard sqlite3_open(file(suffix).path, &db) == SQLITE_OK else { throw POSIXError(.EIO) }
            guard SearchText.register(db) else { throw POSIXError(.EIO) }
            if sql.contains(";") {
                guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw POSIXError(.EIO) }
                return 0
            }
            guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, sqlite3_step(s) == SQLITE_ROW else { throw POSIXError(.EIO) }
            return Int(sqlite3_column_int64(s, 0))
        }
        func damage(_ page: Int, _ suffix: String = "") throws {
            let h = try FileHandle(forWritingTo: file(suffix)); defer { try? h.close() }
            try h.seek(toOffset: UInt64((page - 1) * 4096))
            try h.write(contentsOf: Data(repeating: 0x99, count: 4096))
        }
        func root(_ name: String) throws -> Int { try sql("SELECT rootpage FROM sqlite_master WHERE name='\(name)'") }
        func checkSchema() throws {
            #expect(try sql("SELECT count(*) FROM sqlite_master WHERE name IN ('notes_body','forget')") == 2)
            #expect(try sql("SELECT count(*) FROM pairs") == 2)
            #expect(try sql("SELECT count(*) FROM notes WHERE id=3 AND body='three'") == 1)
            #expect(try sql("INSERT INTO notes(body) VALUES('next') RETURNING id") == 41)
            #expect(try sql("SELECT count(*) FROM pragma_quick_check WHERE quick_check='ok'") == 1)
        }
    }

    @Test func healthyAndMarked() throws {
        let f = try Fixture(), original = try Data(contentsOf: f.url)
        #expect(try Care.healIfNeeded(f.url) == nil)
        #expect(Care.mark(f.url, SQLITE_CORRUPT))
        #expect(try Care.healIfNeeded(f.url) == nil)
        #expect(!FileManager.default.fileExists(atPath: f.file(".check").path))
        #expect(try Data(contentsOf: f.url) == original)
        #expect(Care.repairs(f.url).isEmpty)
    }

    @Test func brokenLeaf() throws {
        let f = try Fixture(), bytes = try Data(contentsOf: f.url)
        // Choose a table leaf, as an interior page could hide hundreds of leaves.
        let pages = (200...550).filter { bytes[($0 - 1) * 4096] == 13 }
        try f.damage(#require(pages.randomElement()))
        #expect(Care.mark(f.url, 11))
        let r = try #require(try Care.healIfNeeded(f.url))
        #expect(r.cut == ["items"])
        #expect(try (2996...2999).contains(f.sql("SELECT count(*) FROM items")))
        #expect(try f.sql("SELECT max(id) FROM items") == 3000)
        #expect(try f.sql("SELECT rowid FROM history_fts WHERE history_fts MATCH 'seven'") == 7)
        #expect(try f.sql("SELECT complete FROM history_files") == 1)
        try f.checkSchema()
    }

    @Test func brokenRootUsesBackupOnlyForMissingRows() throws {
        let f = try Fixture()
        try Care.backUp(f.url, settings: nil)
        try f.sql("UPDATE notes SET body='changed';")
        try f.damage(f.root("items"))
        #expect(Care.mark(f.url, 11))
        let r = try #require(try Care.healIfNeeded(f.url))
        #expect(r.cut == ["items"])
        #expect(r.fromBackup == 3000)
        #expect(try f.sql("SELECT count(*) FROM items") == 3000)
        #expect(try f.sql("SELECT count(*) FROM notes WHERE body='changed'") == 1)
        #expect(try f.sql("SELECT count(*) FROM history_fts") == 2)
    }

    @Test(arguments: [false,true]) func lostHeader(empty: Bool) throws {
        let f = try Fixture(), now = Date(timeIntervalSince1970: 1_800_000_000)
        try Care.backUp(f.url, settings: nil, now: now)
        if empty { try Data().write(to: f.url) } else { try f.damage(1) }
        let r = try #require(try Care.healIfNeeded(f.url))
        #expect(r.why == (empty ? "empty" : "damaged"))
        #expect(r.rows == 0 && r.fromBackup == 3003)
        #expect(r.backupAt == now)
        #expect(try f.sql("SELECT count(*) FROM items") == 3000)
        #expect(try f.sql("SELECT count(*) FROM history_files") == 0)
        try f.checkSchema()
    }

    @Test func dailyCopyCannotReinstatePermissions() throws {
        let f = try Fixture()
        try f.sql("""
            CREATE TABLE kv(k TEXT PRIMARY KEY,v TEXT);
            INSERT INTO kv VALUES('sync.chats.on','1'),('sync.chats.with.A','1'),('sync.shared.A','old'),('sync.agreed.A','old'),('setup.start','tasks');
            CREATE TABLE setup_pending(id TEXT PRIMARY KEY,body TEXT NOT NULL);
            INSERT INTO setup_pending VALUES('yesterday','superseded');
            CREATE TABLE setup_choice(field TEXT PRIMARY KEY,value TEXT NOT NULL);
            INSERT INTO setup_choice VALUES('access.level','"manage"'),('unrelated','true'),('history.on','true'),('history.keep','true');
            INSERT INTO kv VALUES('carry.plan','{"on":true,"takes":["desk"],"through":"air"}'),('mailbox','{"on":true,"everyMac":true,"n":7}');
            """)
        try Care.backUp(f.url, settings: nil)
        try f.sql("DELETE FROM kv WHERE k GLOB 'sync.*'; UPDATE setup_choice SET value='\"read\"' WHERE field='access.level';")
        try f.damage(1)
        _ = try #require(try Care.healIfNeeded(f.url))
        #expect(try f.sql("SELECT count(*) FROM kv WHERE k GLOB 'sync.*'") == 0)
        #expect(try f.sql("SELECT count(*) FROM setup_pending") == 0)
        #expect(try f.sql("SELECT count(*) FROM kv WHERE k='setup.start' AND v='read'") == 1)
        #expect(try f.sql("SELECT count(*) FROM setup_choice WHERE field='access.level' AND value='\"read\"'") == 1)
        #expect(try f.sql("SELECT count(*) FROM setup_choice WHERE field='unrelated' AND value='true'") == 1)
        #expect(try f.sql("SELECT count(*) FROM setup_choice WHERE field IN ('history.on','history.keep') AND value='false'") == 2)
        #expect(try f.sql("SELECT count(*) FROM kv WHERE k='carry.plan' AND json_type(v,'$.on')='false' AND json_extract(v,'$.takes')='[]' AND json_extract(v,'$.through')='air'") == 1)
        #expect(try f.sql("SELECT count(*) FROM kv WHERE k='mailbox' AND json_type(v,'$.on')='false' AND json_type(v,'$.everyMac')='false' AND json_extract(v,'$.n')=7") == 1)
    }

    @Test func missingDatabaseUsesSoundCopyAndKeepsOrphanJournal() throws {
        let f = try Fixture(), wal = Data("pending".utf8)
        try Care.backUp(f.url, settings: nil)
        try Care.backUp(f.url, settings: nil, every: 0)
        try f.damage(1, ".backup")
        try FileManager.default.moveItem(at: f.url, to: f.file(".original"))
        try wal.write(to: f.file("-wal"))
        let r = try #require(try Care.healIfNeeded(f.url))
        #expect(r.kept == nil && r.fromBackup == 3003)
        let files = try FileManager.default.contentsOfDirectory(atPath: f.folder.path)
        let saved = try #require(files.first { $0.contains(".orphan-") && $0.hasSuffix("-wal") })
        #expect(try Data(contentsOf: f.folder.appending(path: saved)) == wal)
        try f.checkSchema()
        try Care.forget(f.url)
        try FileManager.default.moveItem(at: f.url, to: f.file(".reset"))
        #expect(try Care.healIfNeeded(f.url) == nil)
        #expect(!FileManager.default.fileExists(atPath: f.url.path))
    }

    @Test(arguments: [false, true]) func missingDatabaseDoesNotDisplaceAnUnreadableCopy(empty: Bool) throws {
        let f = try Fixture()
        try Care.backUp(f.url, settings: nil)
        try Care.backUp(f.url, settings: nil, every: 0)
        try f.damage(1, ".backup")
        try f.damage(1, ".backup-1")
        let bytes = try Data(contentsOf: f.file(".backup")), older = try Data(contentsOf: f.file(".backup-1"))
        try FileManager.default.moveItem(at: f.url, to: f.file(".original"))
        if empty { try Data().write(to: f.url) }
        #expect(throws: Care.Damaged.self) { try Care.healIfNeeded(f.url) }
        #expect(try Data(contentsOf: f.file(".backup")) == bytes)
        #expect(try Data(contentsOf: f.file(".backup-1")) == older)
        #expect(FileManager.default.fileExists(atPath: f.url.path) == empty)
        if empty { #expect(try Data(contentsOf: f.url).isEmpty) }
    }

    @Test(arguments: ["usage_request", "usage_copy", ""]) func repairsRewindOnlyIncompletePeerHistory(_ omitted: String) async throws {
        let f = try Fixture()
        let end = Date(timeIntervalSince1970: 1_800_000_000), start = end.addingTimeInterval(-3600)
        let peer = UsageCoverage.Mac(id: "mini", title: "Mini", complete: true, from: start, to: end)
        let coverage = String(decoding: try Wire.encoder().encode(peer), as: UTF8.self)
        try f.sql("""
            CREATE TABLE kv(k TEXT PRIMARY KEY,v TEXT);
            INSERT INTO kv VALUES('records.tokens','123'),('records.rev.usage_copy','50'),('usage_book','local'),
              ('usage_totals/mini','20 remote'),('usage_moved.mini','remote 3'),('usage_later.mini','{}'),('usage_coverage','{}');
            CREATE TABLE usage_request(key INTEGER PRIMARY KEY,at REAL);
            CREATE TABLE usage_copy(key INTEGER,mac INTEGER,PRIMARY KEY(key,mac)) WITHOUT ROWID;
            CREATE TABLE usage_file(path TEXT PRIMARY KEY);
            CREATE TABLE usage_peer(mac TEXT PRIMARY KEY,book TEXT,cursor INTEGER,coverage TEXT);
            CREATE TABLE usage_inbox(n INTEGER PRIMARY KEY,mac TEXT,book TEXT,next INTEGER,body BLOB);
            CREATE TABLE usage_move_wait(n INTEGER PRIMARY KEY,mac TEXT,body BLOB);
            INSERT INTO usage_request VALUES(1,4000);
            INSERT INTO usage_copy VALUES(1,2);
            INSERT INTO usage_peer VALUES('mini','remote',22,'\(coverage)');
            INSERT INTO usage_inbox VALUES(1,'mini','remote',23,x'01');
            INSERT INTO usage_move_wait VALUES(1,'mini',x'02');
            """)
        try Care.backUp(f.url, settings: nil)
        // Same layout as a table over the daily limit. Its definition remains in backup_schema.
        if !omitted.isEmpty { try f.sql("DROP TABLE \(omitted);", ".backup") }
        try f.damage(1)
        #expect(try Care.healIfNeeded(f.url)?.readAgain == true)
        for table in ["usage_inbox","usage_move_wait"] {
            #expect(try f.sql("SELECT count(*) FROM \(table)") == (omitted.isEmpty ? 1 : 0))
        }
        #expect(try f.sql("SELECT count(*) FROM kv WHERE k GLOB 'usage_*' AND k<>'usage_book'") == (omitted.isEmpty ? 4 : 0))
        #expect(try f.sql("SELECT count(*) FROM kv WHERE (k,v) IN (('records.tokens','123'),('records.rev.usage_copy','50'))") == 2)
        #expect(try f.sql("SELECT count(*) FROM kv WHERE k='usage_book' AND v<>'local' AND length(v)>0") == 1)
        let db = try Database(path: f.url.path)
        let rows = try await db.run("SELECT * FROM usage_peer WHERE mac='mini'")
        let row = try #require(rows.first), saved = try #require(row["coverage"]?.string)
        #expect(row["cursor"]?.int == (omitted.isEmpty ? 22 : 0))
        var mac = try Wire.decoder().decode(UsageCoverage.Mac.self, from: Data(saved.utf8))
        mac.removed = true
        #expect(mac.to == end && mac.covers(start, end, now: end) == omitted.isEmpty)
        #expect(mac.covers(end, end.addingTimeInterval(60), now: end.addingTimeInterval(60)))
    }

    @Test(arguments: ["usage_inbox", "usage_move_wait"]) func missingFirstPageCannotAdvanceTheCursor(_ queue: String) throws {
        let f = try Fixture()
        let cursor = queue == "usage_inbox" ? "book TEXT NOT NULL,next INTEGER NOT NULL," : ""
        let values = queue == "usage_inbox" ? "'remote',n*10+10," : ""
        try f.sql("""
            CREATE TABLE kv(k TEXT PRIMARY KEY,v TEXT);
            INSERT INTO kv VALUES('usage_moved.mini','remote 10'),('usage_book','local');
            CREATE TABLE usage_request(key INTEGER PRIMARY KEY,at REAL);
            CREATE TABLE usage_copy(key INTEGER PRIMARY KEY);
            CREATE TABLE usage_peer(mac TEXT PRIMARY KEY,book TEXT,cursor INTEGER,coverage TEXT);
            INSERT INTO usage_peer VALUES('mini','remote',10,'{}');
            CREATE TABLE \(queue)(n INTEGER PRIMARY KEY,mac TEXT NOT NULL,\(cursor)body BLOB NOT NULL);
            INSERT INTO \(queue) SELECT n,'mini',\(values)zeroblob(3000) FROM (SELECT 1 n UNION ALL SELECT 2);
            """)
        // Two pages, one row per leaf. The first cell of the interior page points to the left leaf.
        let bytes = try Data(contentsOf: f.url), root = (try f.root(queue) - 1) * 4096
        try #require(bytes[root] == 5)
        let cell = root + Int(bytes[root + 12]) * 256 + Int(bytes[root + 13])
        let leaf = bytes[cell..<(cell + 4)].reduce(0) { $0 * 256 + Int($1) }
        try f.damage(leaf)
        #expect(try f.sql("SELECT length(body) FROM \(queue) WHERE n=2") == 3000)
        #expect(Care.mark(f.url, 11))
        #expect(try Care.healIfNeeded(f.url)?.cut == [queue])
        #expect(try f.sql("SELECT count(*) FROM \(queue)") == 0)
        #expect(try f.sql("SELECT cursor FROM usage_peer") == 0)
        #expect(try f.sql("SELECT count(*) FROM kv WHERE k='usage_moved.mini'") == 0)
        #expect(try f.sql("SELECT count(*) FROM kv WHERE k='usage_book' AND v='local'") == 1)
    }

    @Test func lostExitTotalsScheduleUnchangedFilesAgain() throws {
        let f = try Fixture()
        try f.sql("""
            CREATE TABLE kv(k TEXT PRIMARY KEY,v TEXT);
            INSERT INTO kv VALUES('usage_ends_pass','done'),('records.tokens','123');
            CREATE TABLE usage_file(path TEXT PRIMARY KEY);
            INSERT INTO usage_file VALUES('unchanged');
            CREATE TABLE usage_total(chat INTEGER,model INTEGER,PRIMARY KEY(chat,model)) WITHOUT ROWID;
            INSERT INTO usage_total VALUES(1,2);
            """)
        try f.damage(f.root("usage_total"))
        #expect(Care.mark(f.url, 11))
        #expect(try Care.healIfNeeded(f.url)?.readAgain == true)
        #expect(try f.sql("SELECT count(*) FROM usage_file") == 0)
        #expect(try f.sql("SELECT count(*) FROM kv WHERE k='records.tokens' AND v='123'") == 1)
    }

    /// Requests are left out of the daily copy above half a million. What was learnt from T3 Code may have no chat any more, so that part is in it.
    @Test func whatOnlyT3CodeKnewSurvivesALargeDatabase() throws {
        let f = try Fixture()
        try f.sql("""
            CREATE TABLE kv(k TEXT PRIMARY KEY,v TEXT);
            INSERT INTO kv VALUES('usage_t3_stamp','made up'),('usage_t3_slots','{}'),('usage_book','local');
            CREATE TABLE usage_request(key INTEGER PRIMARY KEY,at REAL);
            CREATE TABLE usage_copy(key INTEGER,mac INTEGER,PRIMARY KEY(key,mac)) WITHOUT ROWID;
            CREATE TABLE usage_t3(k INTEGER PRIMARY KEY,stamp REAL,origin INTEGER,amount INTEGER);
            CREATE TRIGGER usage_forget_t3 AFTER DELETE ON usage_request BEGIN DELETE FROM usage_t3 WHERE k=old.key; END;
            WITH RECURSIVE n(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM n WHERE x<500001) INSERT INTO usage_request SELECT x,x FROM n;
            INSERT INTO usage_copy SELECT key,1 FROM usage_request;
            INSERT INTO usage_t3 VALUES(7,7,1,15),(600000,8,1,15);
            """)
        try Care.backUp(f.url, settings: nil)
        #expect(try f.sql("SELECT count(*) FROM usage_request", ".backup") == 1)
        try f.damage(1)
        #expect(try Care.healIfNeeded(f.url)?.readAgain == true)
        #expect(try f.sql("SELECT count(*) FROM usage_request r JOIN usage_copy c ON c.key=r.key WHERE r.key=7") == 1)
        // One whose request is gone would stand in the way when it is learnt again.
        #expect(try f.sql("SELECT count(*) FROM usage_t3") == 1); #expect(try f.sql("SELECT k FROM usage_t3") == 7)
        #expect(try f.sql("SELECT count(*) FROM kv WHERE k GLOB 'usage_t3_*'") == 0)
        // The rest is counted again, and other Macs are told to ask from the start.
        #expect(try f.sql("SELECT count(*) FROM kv WHERE k='usage_book' AND v<>'local'") == 1)
    }

    @Test(arguments: [true, false]) func aSearchThatLostItsIndexIsNotComplete(_ lost: Bool) throws {
        let f = try Fixture()
        try f.sql("CREATE TABLE kv(k TEXT PRIMARY KEY,v TEXT); INSERT INTO kv VALUES('history_read_once','1'); CREATE TABLE other(id INTEGER PRIMARY KEY, body TEXT); INSERT INTO other VALUES(1,'one');")
        try Care.backUp(f.url, settings: nil)
        try f.damage(lost ? 1 : f.root("other")); if !lost { #expect(Care.mark(f.url, 11)) }
        #expect(try Care.healIfNeeded(f.url) != nil)
        #expect(try f.sql("SELECT count(*) FROM kv WHERE k='history_read_once' AND v='\(lost ? 0 : 1)'") == 1)
    }

    @Test func lostHeaderWithoutBackup() throws {
        let f = try Fixture()
        try f.damage(1)
        let bytes = try Data(contentsOf: f.url), r = try #require(try Care.healIfNeeded(f.url))
        #expect(r.why == "unreadable")
        let kept = try #require(r.kept)
        #expect(try Data(contentsOf: f.folder.appending(path: kept)) == bytes)
        #expect(try f.sql("SELECT count(*) FROM sqlite_master") == 0)
        #expect(Care.repairs(f.url) == [r])
    }

    @Test func virtualTableMarkerAndRepairLimit() throws {
        let f = try Fixture()
        for _ in 0..<3 {
            #expect(Care.mark(f.url, 267))
            #expect(try Care.healIfNeeded(f.url) != nil)
        }
        #expect(!Care.mark(f.url, 11))
        #expect(Care.repairs(f.url).count == 3)
        let files = try FileManager.default.contentsOfDirectory(atPath: f.folder.path)
        #expect(files.filter { $0.contains(".damaged-") }.count == 2)
        #expect(!files.contains("helper.sqlite.check"))
    }

    /// The paths of chats stay out of the daily copy with the lists they belong to. After a repair every file counts as not yet read by a raised rule.
    @Test func whatChatsWereReadByIsNotCopied() throws {
        let f = try Fixture()
        try f.sql("""
            CREATE TABLE reader_rule(reader TEXT,rule TEXT,version INTEGER NOT NULL,PRIMARY KEY(reader,rule)) WITHOUT ROWID;
            CREATE TABLE reader_file(reader TEXT,path TEXT,rule TEXT,version INTEGER NOT NULL,stamp TEXT NOT NULL,PRIMARY KEY(reader,path,rule)) WITHOUT ROWID;
            INSERT INTO reader_rule VALUES('search','mask',2); INSERT INTO reader_file VALUES('search','/home/quetzalorb.jsonl','mask',2,'1');
            """)
        #expect(try Care.backUp(f.url, settings: nil))
        #expect(try f.sql("SELECT count(*) FROM sqlite_master WHERE name='reader_file'", ".backup") == 0)
        #expect(try f.sql("SELECT version FROM reader_rule", ".backup") == 2)
        #expect(try Data(contentsOf: f.file(".backup")).range(of: Data("quetzalorb".utf8)) == nil)
    }

    @Test func backupIntervalAndRefusal() throws {
        let f = try Fixture(), now = Date(), settings = f.folder.appending(path: "example")
        let bytes = Data([0,255,1,0])
        try bytes.write(to: settings)
        #expect(try Care.backUp(f.url, settings: settings, now: now))
        #expect(Care.savedSettings(f.url) == bytes)
        #expect(try !Care.backUp(f.url, settings: nil, now: now.addingTimeInterval(60)))
        #expect(try f.sql("SELECT count(*) FROM sqlite_master WHERE name IN ('notes_body','forget','history_files','history_fts','history_fts_content')", ".backup") == 0)
        let original = try Data(contentsOf: f.file(".backup"))
        try f.damage(f.root("items"))
        #expect(throws: Care.Damaged.self) { try Care.backUp(f.url, settings: nil, now: now.addingTimeInterval(86400)) }
        #expect(try Data(contentsOf: f.file(".backup")) == original)
        #expect(try String(contentsOf: f.file(".check"), encoding: .utf8) == "11")
    }

    @Test func fallsBackToOlderBackup() throws {
        let f = try Fixture(), settings = f.folder.appending(path: "example"), bytes = Data([1,2,3])
        try bytes.write(to: settings)
        try Care.backUp(f.url, settings: settings)
        try Care.backUp(f.url, settings: nil, every: 0)
        try f.damage(1, ".backup")
        #expect(Care.savedSettings(f.url) == bytes)
        try f.damage(1)
        #expect(try Care.healIfNeeded(f.url)?.fromBackup == 3003)
        try f.checkSchema()
    }

    @Test func damagedSearchIndexKeepsContentAndSchedulesReading() throws {
        let f = try Fixture()
        try f.damage(f.root("history_fts_data"))
        #expect(Care.mark(f.url, 267))
        let r = try #require(try Care.healIfNeeded(f.url))
        #expect(r.readAgain)
        #expect(try f.sql("SELECT count(*) FROM history_files WHERE complete=0 AND state IS NULL") == 1)
        #expect(try f.sql("SELECT rowid FROM history_fts WHERE history_fts MATCH 'eight'") == 8)
    }

    @Test func indexWithoutContentQueuesSurvivingMessages() throws {
        let f = try Fixture()
        try f.sql("""
            CREATE TABLE history_messages(seq INTEGER PRIMARY KEY);
            INSERT INTO history_messages VALUES(7),(8);
            CREATE VIRTUAL TABLE history_words USING fts5(body,content='',contentless_delete=1,tokenize='\(SearchText.name)');
            CREATE TABLE history_words_due(id INTEGER PRIMARY KEY);
            """)
        try Care.backUp(f.url, settings: nil)
        #expect(Care.mark(f.url, 267))
        #expect(try Care.healIfNeeded(f.url)?.readAgain == true)
        #expect(try f.sql("SELECT count(*) FROM history_words_due WHERE id IN (7,8)") == 2)
    }

    @Test func missingNamesCannotBeReusedForOldRequests() throws {
        let f = try Fixture()
        try f.sql("""
            CREATE TABLE usage_name(id INTEGER PRIMARY KEY,text TEXT UNIQUE);
            INSERT INTO usage_name VALUES(1,'one');
            CREATE TABLE usage_request(key INTEGER PRIMARY KEY,run INTEGER,at REAL);
            CREATE TABLE usage_copy(key INTEGER,mac INTEGER,PRIMARY KEY(key,mac)) WITHOUT ROWID;
            CREATE TABLE usage_hour(hour INTEGER);
            CREATE TABLE usage_dirty(hour INTEGER PRIMARY KEY);
            CREATE TABLE usage_file(path TEXT PRIMARY KEY);
            """)
        try Care.backUp(f.url, settings: nil)
        try f.sql("""
            INSERT INTO usage_name VALUES(2,'two');
            INSERT INTO usage_request VALUES(1,1,3700),(2,2,7200);
            INSERT INTO usage_copy VALUES(1,1),(2,2);
            INSERT INTO usage_hour VALUES(7200);
            INSERT INTO usage_file VALUES('example');
            """)
        try f.damage(f.root("usage_name"))
        #expect(Care.mark(f.url, 11))
        #expect(try Care.healIfNeeded(f.url)?.readAgain == true)
        #expect(try f.sql("SELECT max(run) FROM usage_request") == 1)
        #expect(try f.sql("SELECT max(mac) FROM usage_copy") == 1)
        #expect(try f.sql("SELECT count(*) FROM usage_hour") == 0)
        #expect(try f.sql("SELECT count(*) FROM usage_file") == 0)
        #expect(try f.sql("SELECT hour FROM usage_dirty") == 3600)
    }

    @Test func interruptedSwapRecoversCommittedWAL() throws {
        let f = try Fixture(), saved = ".damaged-20261201-000000"
        var db: OpaquePointer?
        guard sqlite3_open(f.url.path, &db) == SQLITE_OK else { throw POSIXError(.EIO) }
        defer { sqlite3_close(db) }
        let sql = "PRAGMA journal_mode=WAL; INSERT INTO pairs VALUES(3,'three');"
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw POSIXError(.EIO) }
        // Snapshot the committed WAL before closing the writer checkpoints it.
        let main = try Data(contentsOf: f.url), wal = try Data(contentsOf: f.file("-wal"))
        sqlite3_close(db); db = nil
        // macOS keeps an empty one after closing. The step that was cut off had removed both.
        unlink(f.file("-wal").path); unlink(f.file("-shm").path)
        try main.write(to: f.url)
        try FileManager.default.linkItem(at: f.url, to: f.file(saved))
        try wal.write(to: f.file(saved + "-wal"))
        #expect(Care.mark(f.url, 267))
        #expect(try Care.healIfNeeded(f.url) != nil)
        #expect(try f.sql("SELECT count(*) FROM pairs") == 3)
    }

    /// A program that is not from macOS closed the database last, or only the one file was copied: the side files are gone.
    @Test(arguments: [false, true]) func withoutSideFiles(damaged: Bool) throws {
        let f = try Fixture()
        try f.sql("PRAGMA journal_mode=WAL; INSERT INTO pairs VALUES(3,'three');")
        for end in ["-wal", "-shm"] { unlink(f.file(end).path) }
        let original = try Data(contentsOf: f.url)
        #expect(original[18] == 2)
        if !damaged {
            #expect(try Care.healIfNeeded(f.url) == nil)
            #expect(Care.isSound(f.url) == true)
            #expect(Care.mark(f.url, 11))
            #expect(try Care.healIfNeeded(f.url) == nil)
            #expect(try Data(contentsOf: f.url) == original)
        } else {
            let pages = (200...550).filter { original[($0 - 1) * 4096] == 13 }
            try f.damage(#require(pages.randomElement()))
            #expect(Care.mark(f.url, 11))
            let r = try #require(try Care.healIfNeeded(f.url))
            #expect(r.cut == ["items"])
            #expect(try f.sql("SELECT max(id) FROM items") == 3000)
        }
        #expect(try f.sql("SELECT count(*) FROM pairs") == 3)
    }

    @Test func diskFullLeavesOriginal() throws {
        let f = try Fixture()
        try f.damage(f.root("pairs"))
        let original = try Data(contentsOf: f.url)
        #expect(Care.mark(f.url, 11))
        do { _ = try Care.healIfNeeded(f.url, now: Date(), maxPages: 10); Issue.record("database.full.expected") } // WAITING FOR NEON
        catch let e as Care.SQL { #expect(e.code & 255 == SQLITE_FULL) }
        #expect(try Data(contentsOf: f.url) == original)
        #expect(!FileManager.default.fileExists(atPath: f.file(".new").path))
        #expect(FileManager.default.fileExists(atPath: f.file(".check").path))
        #expect(Care.repairs(f.url).isEmpty)
    }

    @Test func readerAndWriterReportOnce() async throws {
        final class Calls: Sendable { let codes = Mutex<[Int32]>([]) }
        let f = try Fixture(), calls = Calls()
        try f.damage(f.root("items"))
        let db = try Database(path: f.url.path)
        db.damage.whenFound { code in calls.codes.withLock { $0.append(code) } }
        let other = try await db.reader()
        let reader = try #require(other)
        #expect(reader.damage === db.damage)
        for connection in [reader,db,reader] {
            do { try await connection.run("SELECT payload FROM items"); Issue.record("database.damage.expected") } // WAITING FOR NEON
            catch let e as Database.SQLError { #expect(e.code & 255 == SQLITE_CORRUPT) }
        }
        let codes = calls.codes.withLock { $0 }
        #expect(codes.count == 1)
        #expect(codes.first.map { $0 & 255 } == SQLITE_CORRUPT)
    }
}
