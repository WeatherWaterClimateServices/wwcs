## Read configuration from text file

## first determine root path
ROOT_DIR <- normalizePath(getwd(), mustWork=TRUE)
while (!file.exists(file.path(ROOT_DIR, ".git"))) {
  parent <- dirname(ROOT_DIR)
  if (parent == ROOT_DIR) break
  ROOT_DIR <- parent
}

config <- yaml::yaml.load_file(file.path(ROOT_DIR, "WWCS/config.yaml"))
dotenv::load_dot_env(file.path(ROOT_DIR, ".env"))
db_password     <- Sys.getenv("DB_PASSWORD")
db_user         <- Sys.getenv("DB_USERNAME")
db_dev_password <- Sys.getenv("DB_DEV_PASSWORD")
db_dev_user     <- Sys.getenv("DB_DEV_USERNAME")
wwcs_domain = config$wwcs_domain
use_pass = config$use_pass
auth_users = config$auth_users
servicepass = strsplit(Sys.getenv("SERVICE_PASSWORD"), ",")[[1]]
ENV = Sys.getenv("ENV")

minlat = config$minlat
maxlat = config$maxlat
minlon = config$minlon
maxlon = config$maxlon

setlon = config$setlon
setlat = config$setlat

gadm0 = config$gadm0

timezone_country = config$timezone_country
timezone_stationdata = config$timezone_stationdata

wis2wmo_url = config$wis2wmo_url
wis2wmo_collection = config$wis2wmo_collection

dashboard_default_station = config$dashboard_default_station

# Parameters for the EMOS model
train_period = config$train_period
forecast_days = config$forecast_days
miss_val = config$miss_val
emos_formula = config$emos_formula

resolution_gEMOS = config$resolution_gEMOS
gemos_formula = config$gemos_formula

# Parameters for the early warning service

spatial_threshold = config$spatial_threshold
warning_days = config$warning_days
warning_default_station = config$warning_default_station

# Irrigation parameters

irrigation_default_station = config$irrigation_default_station
window = config$window

# Planting parameters

planting_default_station = config$planting_default_station
soil_fcst_days = config$soil_fcst_days
proxy_formula = config$proxy_formula
lag3 = config$lag3
lag2 = config$lag2
lag1 = config$lag1

# Harvest parameters

harvest_default_station = config$harvest_default_station
past_rain_thrs = config$past_rain_thrs
future_rain_thrs = config$future_rain_thrs
past_rain_days = config$past_rain_days
future_rain_days = config$future_rain_days

# Function to query PostgreSQL database (dbname kept for call-site compatibility, ignored)

sqlQuery <- function(query, dbname = NULL) {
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
    on.exit(DBI::dbDisconnect(con))
    result <- DBI::dbGetQuery(con, query)
    return(result)
}

# Function to calculate ET0

calc_et0 <- function(et0_input) {
    dr <- 1 + 0.033 * cos((2 * 3.14 / 365) * et0_input$DOY)
    d <- 0.409 * sin(((2 * 3.14 / 365) * et0_input$DOY) - 1.39)
    ws <- acos(-tan(et0_input$lat) * tan(d))
    SinphiSind <- ws * sin(et0_input$lat) * sin(d)
    CosphiCosdCosw <- cos(et0_input$lat) * cos(d) * sin(ws)
    Term2 <- dr * (SinphiSind + CosphiCosdCosw)
    Term1 <- 0.082 * Term2
    Rs <- ((24 * 60) / 3.14) * Term1
    out <-
      data.frame("time" = et0_input$date,
                 "Evapotranspiration" = 0.0023 * ((et0_input$Tmax + et0_input$Tmin) / 2) *
                   ((et0_input$Tmax - et0_input$Tmin) ^ 0.5) * Rs)
    out$Evapotranspiration[out$Evapotranspiration < 0] = 0
    return(out)
}

division <- function(x, y) {
  x / y
}
