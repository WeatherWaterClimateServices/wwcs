-- One-off load of Boris's curated Sites/MachineAtSite tables (rev 20261216c)
-- into shadow tables (*_new) for verification before the production swap.
--
-- This script is NOT applied by createdb.sh (it only globs *.sql in the parent
-- directory). Run it manually, off-hours, after a fresh mysqldump of Machines
-- and SitesHumans:
--
--   cd <directory containing the two CSV files>
--   mariadb --local-infile=1 -u root -p < /path/to/load_Sites_MachineAtSite_20261216c.sql
--
-- Notes:
--   * LOAD DATA paths are client-side, relative to the directory you run from
--     (the two filenames are hardcoded below; edit if you keep them elsewhere).
--   * Requires local_infile=ON server-side (SET GLOBAL below needs SUPER/root).
--   * Expected values come from the 2026-12-15 dump analysis; production will
--     differ slightly for the observation-dependent checks if new data arrived.
--   * The swap itself is manual afterwards; see the comments at the bottom.

SET GLOBAL local_infile = ON;

-- ---------------------------------------------------------------- LOAD ------

DROP TABLE IF EXISTS Machines.MachineAtSite_new;
DROP TABLE IF EXISTS SitesHumans.Sites_new;

CREATE TABLE Machines.MachineAtSite_new LIKE Machines.MachineAtSite;
CREATE TABLE SitesHumans.Sites_new LIKE SitesHumans.Sites;

LOAD DATA LOCAL INFILE 'MachineAtSite_202612110915_revBoris_20261216c.csv'
  INTO TABLE Machines.MachineAtSite_new CHARACTER SET utf8mb4
  FIELDS TERMINATED BY ',' ENCLOSED BY '"' ESCAPED BY '"'
  LINES TERMINATED BY '\n' IGNORE 1 LINES;

-- Sites: nullable columns must be normalised with NULLIF. A naive load has two
-- silent failure modes against this table definition:
--   * warnlevels carries CHECK (json_valid(warnlevels)): empty fields load as
--     '' (not valid JSON) and the row is silently DROPPED (12 rows at stake);
--   * empty text fields load as '' and empty slope/azimuth as 0, while the
--     existing table stores NULL for all of these.
-- Loading those columns via user variables + SET NULLIF gives '' -> NULL,
-- matching the current data. altitude/latitude/longitude are always present
-- in the CSV and load directly.
LOAD DATA LOCAL INFILE 'Sites_202612110915_revBoris_20261216c.csv'
  INTO TABLE SitesHumans.Sites_new CHARACTER SET utf8mb4
  FIELDS TERMINATED BY ',' ENCLOSED BY '"' ESCAPED BY '"'
  LINES TERMINATED BY '\n' IGNORE 1 LINES
  (siteID, @siteName, latitude, longitude, altitude, @slope, @azimuth,
   @district, @jamoat, @village,
   irrigation, avalanche, coldwave, @fieldproperties, @warnlevels,
   heatwave, type, planting, harvest, forecast, @region)
SET siteName        = NULLIF(@siteName, ''),
    slope           = NULLIF(@slope, ''),
    azimuth         = NULLIF(@azimuth, ''),
    district        = NULLIF(@district, ''),
    jamoat          = NULLIF(@jamoat, ''),
    village         = NULLIF(@village, ''),
    fieldproperties = NULLIF(@fieldproperties, ''),
    warnlevels      = NULLIF(@warnlevels, ''),
    region          = NULLIF(@region, '');

-- If a count below is off, run SHOW WARNINGS; to see what LOAD DATA skipped.

-- ------------------------------------------------------- VERIFICATION -------

-- 01 row counts (expect 634 / 391)
SELECT '01 MachineAtSite_new rows (expect 634)' AS check_, COUNT(*) AS value_ FROM Machines.MachineAtSite_new;
SELECT '02 Sites_new rows (expect 391)' AS check_, COUNT(*) AS value_ FROM SitesHumans.Sites_new;

-- 03 exact duplicate rows (expect 0)
SELECT '03 duplicate MAS rows (expect 0)' AS check_, COUNT(*) AS value_ FROM (
  SELECT siteID, loggerID, startDate, endDate, COUNT(*) c
  FROM Machines.MachineAtSite_new
  GROUP BY siteID, loggerID, startDate, endDate HAVING c > 1) t;

-- 04 reversed windows (expect 0)
SELECT '04 MAS startDate > endDate (expect 0)' AS check_, COUNT(*) AS value_
FROM Machines.MachineAtSite_new WHERE startDate > endDate;

-- 05 zero-length windows (expect 0; the 70 TJHydroMet placeholders are gone)
SELECT '05 MAS zero-length windows (expect 0)' AS check_, COUNT(*) AS value_
FROM Machines.MachineAtSite_new WHERE startDate = endDate;

-- 06 overlapping windows for the same (siteID, loggerID) pair (expect 0)
SELECT '06 MAS overlapping pairs (expect 0; list below)' AS check_, COUNT(*) AS value_ FROM (
  SELECT a.siteID, a.loggerID
  FROM Machines.MachineAtSite_new a
  JOIN Machines.MachineAtSite_new b
    ON a.loggerID = b.loggerID AND a.siteID = b.siteID
  WHERE a.startDate < b.startDate AND b.startDate <= a.endDate) t;
SELECT a.siteID, a.loggerID, a.startDate, a.endDate, b.startDate AS b_start, b.endDate AS b_end
FROM Machines.MachineAtSite_new a
JOIN Machines.MachineAtSite_new b
  ON a.loggerID = b.loggerID AND a.siteID = b.siteID
WHERE a.startDate < b.startDate AND b.startDate <= a.endDate;

-- 07 MAS siteIDs missing from Sites_new (expect 0)
SELECT '07 MAS siteIDs missing in Sites_new (expect 0; list below)' AS check_, COUNT(*) AS value_ FROM (
  SELECT m.siteID
  FROM Machines.MachineAtSite_new m
  LEFT JOIN SitesHumans.Sites_new s ON s.siteID = m.siteID
  WHERE s.siteID IS NULL) t;
SELECT m.siteID
FROM Machines.MachineAtSite_new m
LEFT JOIN SitesHumans.Sites_new s ON s.siteID = m.siteID
WHERE s.siteID IS NULL;

-- 08 Sites_new with no assignment (informational; expect exactly these 5)
SELECT s.siteID
FROM SitesHumans.Sites_new s
LEFT JOIN Machines.MachineAtSite_new m ON m.siteID = s.siteID
WHERE m.siteID IS NULL;

-- 09 SUGD001-S fully purged (expect 0 in both tables)
SELECT '09 SUGD001-S in MAS (expect 0)' AS check_, COUNT(*) AS value_
FROM Machines.MachineAtSite_new WHERE siteID = 'SUGD001-S';
SELECT '10 SUGD001-S in Sites (expect 0)' AS check_, COUNT(*) AS value_
FROM SitesHumans.Sites_new WHERE siteID = 'SUGD001-S';

-- 11 dropped AYNI004 logger must have no coverage (expect 0)
SELECT '11 coverage of 40:91:51:33:10:50 (expect 0)' AS check_, COUNT(*) AS value_
FROM Machines.MachineObs o
JOIN Machines.MachineAtSite_new m
  ON o.loggerID = m.loggerID AND o.timestamp BETWEEN m.startDate AND m.endDate
WHERE o.loggerID = '40:91:51:33:10:50';

-- Spot coverage checks (indexed per-logger joins; values from the 2026-12-15
-- dump — production may be slightly higher if these loggers still transmit)
SELECT m.siteID, m.loggerID, COUNT(*) AS covered
FROM Machines.MachineObs o
JOIN Machines.MachineAtSite_new m
  ON o.loggerID = m.loggerID AND o.timestamp BETWEEN m.startDate AND m.endDate
WHERE (m.siteID = 'DAN004' AND m.loggerID = '70:b8:f6:02:ac:68')
   OR (m.siteID = 'FAR001' AND m.loggerID IN ('24:6f:28:45:e8:8', '24:6f:28:45:e8:08'))
   OR (m.siteID = 'DYU01_ECO' AND m.loggerID = 'ac:67:b2:fa:0:50')
   OR (m.siteID = 'LAKH012' AND m.loggerID = '70:b8:f6:02:9d:58')
   OR (m.siteID = 'DAR004' AND m.loggerID IN ('80:64:6f:fb:fe:bc', '70:b8:f6:02:a8:e8'))
   OR (m.siteID = 'BUS004' AND m.loggerID IN ('34:98:7a:89:2b:38', '70:b8:f6:02:a8:ec'))
   OR (m.siteID = 'LAKH007' AND m.loggerID = '58:bf:25:eb:18:38')
GROUP BY m.siteID, m.loggerID, m.startDate, m.endDate;
-- expected covered (12-15 dump):
--   DAN004  70:b8:f6:02:ac:68  37281
--   FAR001  24:6f:28:45:e8:8  116662
--   FAR001  24:6f:28:45:e8:08 10176
--   DYU01_ECO ac:67:b2:fa:0:50 43961
--   LAKH012 70:b8:f6:02:9d:58 66522
--   DAR004  80:64:6f:fb:fe:bc 69622
--   DAR004  70:b8:f6:02:a8:e8 9183
--   BUS004  34:98:7a:89:2b:38 38291
--   BUS004  70:b8:f6:02:a8:ec 35309
--   LAKH007 58:bf:25:eb:18:38 30739

-- 12 optional full coverage count (heavy: scans all of MachineObs; off-hours
--    only). Expect ~37,339,125 on the 12-15 dump (99.433%).
-- SELECT COUNT(*) FROM Machines.MachineObs o
-- JOIN Machines.MachineAtSite_new m
--   ON o.loggerID = m.loggerID AND o.timestamp BETWEEN m.startDate AND m.endDate;

-- 13 informational: siteIDs with leading/trailing whitespace (expect the
--     known 'MS Gorbunov ' row; intentional, matches current data).
--     LENGTH-based: '<>' comparisons ignore trailing spaces in this collation.
SELECT '13 Sites with padded siteID (expect 1: MS Gorbunov)' AS check_, COUNT(*) AS value_
FROM SitesHumans.Sites_new WHERE LENGTH(siteID) <> LENGTH(TRIM(siteID));

-- 14 NULL conventions (expect: warnlevels NULL=12, slope/azimuth NULL=391)
SELECT '14 warnlevels IS NULL (expect 12)' AS check_, COUNT(*) AS value_
FROM SitesHumans.Sites_new WHERE warnlevels IS NULL;
SELECT '15 slope IS NULL (expect 391)' AS check_, COUNT(*) AS value_
FROM SitesHumans.Sites_new WHERE slope IS NULL;

-- -------------------------------------------------------------- THE SWAP ----
-- Manual, after the checks above look right. Do BOTH tables in ONE statement
-- (atomic across tables):
--
--   RENAME TABLE Machines.MachineAtSite     TO Machines.MachineAtSite_bak,
--                Machines.MachineAtSite_new TO Machines.MachineAtSite,
--                SitesHumans.Sites          TO SitesHumans.Sites_bak,
--                SitesHumans.Sites_new      TO SitesHumans.Sites;
--
-- Then:
--   1. Reconcile rows registered since the snapshot from MachineAtSite_bak
--      (stations that registered between the CSV export and the swap).
--   2. Smoke-test: v_machineobs row count vs. pre-swap, the map dashboard,
--      and POST /register with a test logger.
--   3. Keep Sites_bak / MachineAtSite_bak until the Django migration has run.
