# Required Libraries
# ------------------------------------------------
library(tidyr)
library(tidyverse)
library(lubridate)
library(RPostgres)

# SET GLOBAL PARAMETERS - coming from .Rprofile and config.yaml
# -------------------------------------------------------------
con <- DBI::dbConnect(
  RPostgres::Postgres(),
  host     = "localhost",
  port     = 5432,
  dbname   = ifelse(ENV == "PROD", "wwcs", "wwcs_dev"),
  user     = ifelse(ENV == "PROD", db_user, db_dev_user),
  password = ifelse(ENV == "PROD", db_password, db_dev_password),
  bigint   = "integer",
  timezone = timezone_stationdata
)
on.exit(DBI::dbDisconnect(con), add = TRUE)

# READ DATA
# ------------------------------------------------
emos.file <- file.path(ROOT_DIR, "WWCS/dashboard/appdata/emos.fst")
emos <- fst::read_fst(emos.file)
picto.file <- file.path(ROOT_DIR, "WWCS/dashboard/appdata/pictocodes_daytime.fst")
pictos <- fst::read_fst(picto.file)

forecasts <- emos %>%
  dplyr::mutate(date = as.Date(date(time))) %>%
  dplyr::group_by(siteID, reftime, date) %>%
  dplyr::summarize(
    Tmax = round(max(WWCS), 2),
    Tmin = round(min(WWCS), 2),
    Tmean = round(mean(WWCS), 2),
    Precip = round(sum(IFS_PR_mea), 1),
    .groups = "drop"
  )

icons <- pictos %>%
  dplyr::mutate(icon = paste0(icon, "d.png")) %>% ## expect for filename: {WMO-code}d.png
  dplyr::select(reftime, date, siteID, icon)  %>%
  dplyr::as_tibble()

forecasts <- forecasts %>%
  dplyr::left_join(icons) %>%
  dplyr::mutate(day = as.numeric(difftime(date, reftime, units =
                                            "days"))) %>%
  dplyr::mutate(date = as.Date(reftime)) %>%
  dplyr::select(-c("reftime")) %>%
  dplyr::arrange(siteID, date, day, Tmax, Tmin, Tmean, Precip, icon) %>%
  dplyr::filter(day < 6)

forecast.file <- file.path(ROOT_DIR, "WWCS/dashboard/service/forecasts/forecasts_api.csv")
readr::write_delim(forecasts, file = forecast.file, delim = ",")

# --------------------------------
# Expand API for day and night
# --------------------------------
picto_6h_file <- file.path(ROOT_DIR, "WWCS/dashboard/appdata/pictocodes_6hourly.fst")
icons_6hourly <- fst::read_fst(picto_6h_file) %>%
  dplyr::mutate(icon = paste0(icon, ifelse(timeofday %in% 2:3, "d", "n"), ".png")) %>%
  dplyr::select(reftime, date, siteID, icon, timeofday)  %>%
  dplyr::as_tibble()


# Group by 0 am - 6 am, 7 am - 12 am, 1 pm - 6 pm, 7 pm - 12 pm
forecasts_6hourly <- emos %>%
  dplyr::mutate(
    date = as.Date(date(time)),
    timeofday = ifelse(hour(time) <= 6, 1, ifelse(hour(time) < 12, 2,
                ifelse(hour(time) < 18, 3, 4))),
    daynight = ifelse(timeofday == 1 |
                        timeofday == 4, "night", "day")
  ) %>%
  dplyr::group_by(siteID, reftime, date, timeofday) %>%
  dplyr::summarize(
    Tmax = round(max(WWCS), 2),
    Tmin = round(min(WWCS), 2),
    Tmean = round(mean(WWCS), 2),
    Precip = round(sum(IFS_PR_mea), 1),
    .groups = "drop"
  ) %>%
  dplyr::left_join(icons_6hourly) %>%
  dplyr::mutate(day = as.numeric(difftime(date, reftime, units = "days"))) %>%
  dplyr::mutate(date = as.Date(reftime)) %>%
  dplyr::select(-c("reftime")) %>%
  dplyr::arrange(siteID, date, day, timeofday) %>%
  dplyr::filter(day < 6)

forecast_6h.file <- file.path(ROOT_DIR, "WWCS/dashboard/service/forecasts/forecasts_6hourly_api.csv")
readr::write_delim(forecasts_6hourly, file = forecast_6h.file, delim = ",")

forecasts <- forecasts %>%
  dplyr::mutate(timeofday = -1)

forecasts_all <- rbind(forecasts, forecasts_6hourly) %>%
  dplyr::arrange(siteID, date, day) 


# Write Into Data Base
# ------------------------------------------------

forecasts_all <- forecasts_all %>% filter(date >= Sys.Date() - days(5))

for (i in 1:nrow(forecasts_all)) {
  tryCatch(
    expr = {
      DBI::dbExecute(
        con,
        'INSERT INTO services_forecast ("siteID", date, "Tmax", "Tmin", "Tmean", "Precip", icon, day, timeofday)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
         ON CONFLICT ("siteID", date, day, timeofday) DO UPDATE SET
           "Tmax"   = EXCLUDED."Tmax",
           "Tmin"   = EXCLUDED."Tmin",
           "Tmean"  = EXCLUDED."Tmean",
           "Precip" = EXCLUDED."Precip",
           icon     = EXCLUDED.icon',
        params = list(
          forecasts_all$siteID[i],
          forecasts_all$date[i],
          forecasts_all$Tmax[i],
          forecasts_all$Tmin[i],
          forecasts_all$Tmean[i],
          forecasts_all$Precip[i],
          forecasts_all$icon[i],
          forecasts_all$day[i],
          forecasts_all$timeofday[i]
        )
      )
    },
    error = function(err) {
      print(err)
    }
  )
}

# Delete all entries in the table "services_forecast" which are older than two months

DBI::dbExecute(
  con,
  "DELETE FROM services_forecast WHERE date < NOW() - INTERVAL '2 months'"
)
