/// Forward-only schema migrations, applied in order. `PRAGMA user_version` holds the number applied.
/// Never edit a shipped migration; add a new one.
enum Migrations {
    static let all: [String] = [
        // 1: initial schema
        """
        CREATE TABLE memory_samples (
            time REAL NOT NULL PRIMARY KEY,
            pressure INTEGER NOT NULL,
            swap_in REAL NOT NULL,
            swap_out REAL NOT NULL,
            compression REAL NOT NULL,
            decompression REAL NOT NULL,
            page_in REAL NOT NULL,
            compressor_bytes INTEGER NOT NULL,
            swap_used_bytes INTEGER NOT NULL,
            physical_bytes INTEGER NOT NULL
        ) WITHOUT ROWID;

        CREATE TABLE app_groups (
            id INTEGER PRIMARY KEY,
            key TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            bundle_path TEXT
        );

        CREATE TABLE app_sample_times (
            time REAL NOT NULL PRIMARY KEY,
            skipped_processes INTEGER NOT NULL
        ) WITHOUT ROWID;

        CREATE TABLE app_memory_samples (
            time REAL NOT NULL,
            group_id INTEGER NOT NULL REFERENCES app_groups(id),
            footprint_bytes INTEGER NOT NULL,
            process_count INTEGER NOT NULL,
            largest_pid INTEGER NOT NULL,
            PRIMARY KEY (time, group_id)
        ) WITHOUT ROWID;

        CREATE TABLE disk_samples (
            time REAL NOT NULL PRIMARY KEY,
            available_bytes INTEGER NOT NULL,
            important_available_bytes INTEGER NOT NULL,
            total_bytes INTEGER NOT NULL
        ) WITHOUT ROWID;

        CREATE TABLE buckets (
            id INTEGER PRIMARY KEY,
            path TEXT NOT NULL UNIQUE
        );

        CREATE TABLE bucket_sizes (
            time REAL NOT NULL,
            bucket_id INTEGER NOT NULL REFERENCES buckets(id),
            bytes INTEGER NOT NULL,
            status INTEGER NOT NULL,
            PRIMARY KEY (bucket_id, time)
        ) WITHOUT ROWID;
        CREATE INDEX bucket_sizes_time ON bucket_sizes(time);

        CREATE TABLE fsevent_buckets (
            hour REAL NOT NULL,
            bucket_id INTEGER NOT NULL REFERENCES buckets(id),
            events INTEGER NOT NULL,
            PRIMARY KEY (hour, bucket_id)
        ) WITHOUT ROWID;

        CREATE TABLE snapshot_counts (
            time REAL NOT NULL PRIMARY KEY,
            count INTEGER NOT NULL
        ) WITHOUT ROWID;

        CREATE TABLE hourly_rollups (
            hour REAL NOT NULL,
            metric TEXT NOT NULL,
            min REAL NOT NULL,
            max REAL NOT NULL,
            mean REAL NOT NULL,
            samples INTEGER NOT NULL,
            PRIMARY KEY (metric, hour)
        ) WITHOUT ROWID;

        CREATE TABLE alerts (
            id INTEGER PRIMARY KEY,
            time REAL NOT NULL,
            kind TEXT NOT NULL,
            title TEXT NOT NULL,
            body TEXT NOT NULL,
            payload TEXT NOT NULL
        );
        CREATE INDEX alerts_time ON alerts(time);

        CREATE TABLE state (
            key TEXT NOT NULL PRIMARY KEY,
            value TEXT NOT NULL
        ) WITHOUT ROWID;
        """,
        // 2: how long each sizing took, so a restart doesn't treat every folder as slow
        """
        ALTER TABLE bucket_sizes ADD COLUMN elapsed REAL;
        """,
        // 3: when a folder first seen with contents was created, so growth can count from zero
        """
        ALTER TABLE bucket_sizes ADD COLUMN created REAL;
        """,
    ]

    /// Applies any migrations newer than the database's `user_version`. Each runs in its own transaction.
    static func migrate(_ database: SQLiteDatabase, migrations: [String] = all) throws {
        let current = database.userVersion
        guard current < migrations.count else { return }
        for (index, sql) in migrations.enumerated() where index >= current {
            try database.transaction {
                try database.execute(sql)
                try database.setUserVersion(index + 1)
            }
        }
    }
}
