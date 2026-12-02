# Load required libraries
library(shiny)
library(leaflet)
library(httr)
library(jsonlite)
library(RPostgres)
library(DBI)
library(pool)
library(tidyverse)
library(shiny.i18n)
library(lubridate)
library(plotly)
library(shinydashboard)
library(shinymanager)

# Load the credentials - to come from .Rprofile and config.yaml
ROOT_DIR <- normalizePath(getwd(), mustWork=TRUE)
while (!file.exists(file.path(ROOT_DIR, ".git"))) {
  parent <- dirname(ROOT_DIR)
  if (parent == ROOT_DIR) break
  ROOT_DIR <- parent
}
source(file.path(ROOT_DIR, 'WWCS/.Rprofile'))

pool <-
  pool::dbPool(
    RPostgres::Postgres(),
    host     = "localhost",
    port     = 5432,
    dbname   = ifelse(ENV == "PROD", "wwcs", "wwcs_dev"),
    user     = ifelse(ENV == "PROD", db_user, db_dev_user),
    password = ifelse(ENV == "PROD", db_password, db_dev_password),
    bigint   = "integer",
    timezone = timezone_stationdata
  )
onStop(function() poolClose(pool))

credentials <- data.frame(
  user = auth_users,
  password = servicepass,
  start = c("2019-04-15"),
  stringsAsFactors = FALSE
)

# Load global parameters

# Read administrative areas
bd <- sf::st_read(
  paste0(ROOT_DIR, "/WWCS/boundaries/gadm41_", gadm0, "_2.shp"),
  as_tibble = TRUE
) %>%
  dplyr::rename(district = NAME_2) %>%
  dplyr::select(c(district, geometry))
if (gadm0 == "TJK") bd$district[14] <- "Rudaki2"

mask <- readRDS(file.path(ROOT_DIR, "WWCS/boundaries/mask.rds"))

# Fetch and join all station data from the database
fetch_mapdata <- function() {
  sites <-
    dbReadTable(pool, "core_site") %>%
    dplyr::rename(siteID = site_id) %>%
    distinct(siteID, .keep_all = TRUE) %>%
    as_tibble()

  deployments <-
    dbReadTable(pool, "stations_machineatsite") %>%
    as_tibble()

  lastobs <-
    dbGetQuery(pool, '
    SELECT dt.*
    FROM stations_machineobservation dt
    INNER JOIN (
      SELECT "loggerID", MAX(timestamp) AS max_timestamp
      FROM stations_machineobservation
      GROUP BY "loggerID"
    ) dt_max ON dt."loggerID" = dt_max."loggerID" AND dt.timestamp = dt_max.max_timestamp
    ') %>%
    as_tibble() %>%
    dplyr::select(-siteID) %>%
    dplyr::mutate(timestamp = lubridate::with_tz(as.POSIXct(timestamp,
                     tz = timezone_stationdata), tz = timezone_country))

  sites %>%
    dplyr::left_join(deployments, by = c("siteID"), multiple = "all") %>%
    dplyr::left_join(lastobs, by = c("loggerID")) %>%
    dplyr::mutate(status = ifelse(
      timestamp > Sys.time() - hours(1),
      "green",
      ifelse(timestamp > Sys.time() - hours(24), "orange", "red")
    )) %>%
    dplyr::mutate(status = ifelse(is.na(timestamp), "red", status)) %>%
    dplyr::mutate(status = ifelse(is.na(ta) | ta < -100, "red", status)) %>%
    dplyr::mutate(time_diff = ifelse(
      is.na(timestamp),
      NA,
      difftime(Sys.time(), timestamp, units = "hours")
    )) %>%
    dplyr::mutate(time_lastobs = ifelse(time_diff < 24, floor(time_diff), round(time_diff / 24, 0))) %>%
    dplyr::group_by(siteID) %>%
    dplyr::filter(timestamp == max(timestamp)) %>%
    dplyr::ungroup()
}

# Global reactive value — one copy shared across all sessions
mapdata_rv <- reactiveVal(fetch_mapdata())

# Refresh every 10 minutes using Shiny's event loop (not per-session)
refresh_loop <- function() {
  mapdata_rv(fetch_mapdata())
  later::later(refresh_loop, 600)
}
later::later(refresh_loop, 600)

bounds <- 5

# Function to align element in the center
alignCenter <- function(el) {
  htmltools::tagAppendAttributes(el, style = "margin-left:auto;margin-right:auto;")
}

# Define UI
ui <- fluidPage(
  # Add favicon
  tags$head(
    tags$link(rel = "shortcut icon", href = "dashboard_favicon.ico")
  ),
  shinybrowser::detect(),
  tags$style(type = "text/css", "#map {height: calc(90vh) !important;}; "),
  tags$style(type = 'text/css', '.modal-dialog { width: fit-content !important};'),
  tags$style(
    HTML(
      ".modal-content {
              max-height: calc(100vh); /* Adjust 150px to accommodate header/footer if necessary */
              overflow-y: auto; /* Enable vertical scrolling if content overflows */
            }"
    )
  ),
  tags$head(tags$style(
    HTML(
      "/* Custom CSS styles */
            .awesome-marker i {
	          font-size: 11px !important;
            }"
    )
  )),
  leafletOutput("map"),
  # Add a text output from "status"
  verbatimTextOutput("status")
)

# Wrap your UI with secure_app
if ("map" %in% use_pass){
  ui <- secure_app(ui)
} else {
  ui
}

# Define Server
server <- function(input, output, session) {

  # ------------------------------- Login Security

  # call the server part
  # check_credentials returns a function to authenticate users
  res_auth <- secure_server(check_credentials = check_credentials(credentials))

  output$auth_output <- renderPrint({
    reactiveValuesToList(res_auth)
    updateTabItems(session, "sidebar", "overview")
  })


  # Initialize reactive values

  selected <- reactiveValues(
    id = NA,
    name = NA,
    logger = NA,
    altitude = NA,
    startdate = NA,
    lat = NA,
    lon = NA,
    status = NA,
    lastobs = NA,
    title = NA,
    type = NA
  )

  station_data <- reactiveValues(data = NULL)


  # Render the leaflet map (base layers only — markers updated reactively below)
  output$map <- renderLeaflet({
    leaflet("map", options = leafletOptions(minZoom = 6, maxZoom = 17)) %>%
      setView(lng = setlon,
              lat = setlat,
              zoom = 8) %>%
      setMaxBounds(
        lng1 = setlon - bounds,
        lat1 = setlat - bounds,
        lng2 = setlon + bounds,
        lat2 = setlat + bounds
      ) %>%
      addTiles(group = "Street View") %>%
      addPolygons(
        data = mask,
        color = "black",
        fillColor = "white",
        fillOpacity = 1,
        weight = 2
      ) %>%
      addPolygons(
        layerId = as.character(bd$district),
        label = as.character(bd$district),
        data = bd$geometry,
        fillOpacity = 0,
        color = "black",
        weight = 2
      ) %>%
      addLayersControl(
        position = c("bottomright"),
        overlayGroups = c("Basic", "ClimaVue50", "AirQ", "Other"),
        options = layersControlOptions(collapsed = TRUE)
      )
  })


  # Update markers whenever mapdata_rv changes (on load and every 10-min refresh)
  observe({
    mapdata <- mapdata_rv()

    climavue <- which(mapdata$type == "WWCS" & !is.na(mapdata$lightning_count))
    airq     <- which(mapdata$type == "WWCS" & !is.na(mapdata$PM25))
    basic    <- setdiff(which(mapdata$type == "WWCS"), c(climavue, airq))
    ready_hydromet <- which(mapdata$status == "green" & mapdata$type != "WWCS")
    hold_hydromet  <- which(mapdata$status != "green" & mapdata$type != "WWCS")

    proxy <- leafletProxy("map") %>%
      clearGroup("Basic") %>%
      clearGroup("ClimaVue50") %>%
      clearGroup("AirQ") %>%
      clearGroup("Other")

    if (length(basic) > 0) {
      my.text <- paste0(round(unlist(mapdata[basic, "ta"])), " \n ", "°C")
      my.text[mapdata$status[basic] != "green"] <- paste0(NA)
      proxy %>%
        addAwesomeMarkers(
          lng = mapdata$longitude[basic],
          lat = mapdata$latitude[basic],
          label = mapdata$siteID[basic],
          layerId = mapdata$siteID[basic],
          icon = awesomeIcons(
              markerColor = mapdata$status[basic],
              iconColor = "white",
              squareMarker = F,
              icon = NULL,
              text = my.text,
              fontFamily = "Helvetica"
          ),
          group = "Basic",
          labelOptions = labelOptions(
            style = list(
              "color" = "white",
              "font-size" = "14px",
              "background-color" = "#404040",
              "border-color" = "#404040",
              "font-weight" = "bold"
            )
          )
        )
    }

    if (length(climavue) > 0) {
      my.text <- paste0(round(unlist(mapdata[climavue, "ta"])), " \n ", "°C")
      my.text[mapdata$status[climavue] != "green"] <- paste0(NA)
      proxy %>%
        addAwesomeMarkers(
          lng = mapdata$longitude[climavue],
          lat = mapdata$latitude[climavue],
          label = mapdata$siteID[climavue],
          layerId = mapdata$siteID[climavue],
          icon = awesomeIcons(
              markerColor = mapdata$status[climavue],
              iconColor = "white",
              squareMarker = F,
              icon = NULL,
              text = my.text,
              fontFamily = "Helvetica"
          ),
          group = "ClimaVue50",
          labelOptions = labelOptions(
            style = list(
              "color" = "white",
              "font-size" = "14px",
              "background-color" = "#404040",
              "border-color" = "#404040",
              "font-weight" = "bold"
            )
          )
        )
    }

    if (length(airq) > 0) {
      my.text <- paste0(round(unlist(mapdata[airq, "PM25"])), " \n ", "ppm")
      my.text[mapdata$status[airq] != "green"] <- paste0(NA)
      proxy %>%
        addAwesomeMarkers(
          lng = mapdata$longitude[airq],
          lat = mapdata$latitude[airq],
          label = mapdata$siteID[airq],
          layerId = mapdata$siteID[airq],
          icon = awesomeIcons(
              markerColor = "darkgreen",
              iconColor = "white",
              squareMarker = F,
              icon = NULL,
              text = my.text,
              fontFamily = "Helvetica"
          ),
          group = "AirQ",
          labelOptions = labelOptions(
            style = list(
              "color" = "white",
              "font-size" = "14px",
              "background-color" = "#404040",
              "border-color" = "#404040",
              "font-weight" = "bold"
            )
          )
        )
    }

    if (length(ready_hydromet) > 0) {
      proxy %>%
        addAwesomeMarkers(
          lng = mapdata$longitude[ready_hydromet],
          lat = mapdata$latitude[ready_hydromet],
          label = mapdata$siteID[ready_hydromet],
          layerId = mapdata$siteID[ready_hydromet],
          icon = awesomeIcons(
            markerColor = "blue",
            iconColor = "white",
            squareMarker = F,
            icon = NULL,
            text = paste0(round(unlist(mapdata[ready_hydromet, "ta"])), " \n ", "°C"),
            fontFamily = "Helvetica"
          ),
          group = "Other",
          labelOptions = labelOptions(
            style = list(
              "color" = "white",
              "font-size" = "14px",
              "background-color" = "#404040",
              "border-color" = "#404040",
              "font-weight" = "bold"
            )
          )
        )
    }

    if (length(hold_hydromet) > 0) {
      proxy %>%
        addAwesomeMarkers(
          lng = mapdata$longitude[hold_hydromet],
          lat = mapdata$latitude[hold_hydromet],
          label = mapdata$siteID[hold_hydromet],
          layerId = mapdata$siteID[hold_hydromet],
          icon = awesomeIcons(
            markerColor = "lightblue",
            iconColor = "white",
            squareMarker = F,
            icon = NULL,
            text = paste0(NA),
            fontFamily = "Helvetica"
          ),
          group = "Other",
          labelOptions = labelOptions(
            style = list(
              "color" = "white",
              "font-size" = "14px",
              "background-color" = "#404040",
              "border-color" = "#404040",
              "font-weight" = "bold"
            )
          )
        )
    }
  })

  output$status <- renderText({
    mapdata <- mapdata_rv()
    total  <- nrow(mapdata %>% dplyr::filter(type == "WWCS"))
    green  <- nrow(filter(mapdata, status == "green"  & type == "WWCS"))
    orange <- nrow(filter(mapdata, status == "orange" & type == "WWCS"))
    red    <- nrow(filter(mapdata, status == "red"    & type == "WWCS"))
    paste0(
      total,  " WWCS stations - ",
      green,  " on time stations - ",
      orange, " late stations - ",
      red,    " very late stations"
    )
  })


  # Create a reactive value to store the selected siteID

  observeEvent(input$range, {

    station_data$data <- dbGetQuery(pool,
      'SELECT * FROM stations_machineobservation WHERE "loggerID" = $1 AND timestamp BETWEEN $2 AND $3',
      params = list(selected$logger, input$range[1], input$range[2] + 1)
    ) %>%
      as_tibble() %>%
      dplyr::mutate(timestamp = lubridate::with_tz(as.POSIXct(timestamp,
                      tz = timezone_stationdata), tz = timezone_country))

  })


  # -------------------------------  Map Marker Click Event

  observeEvent(input$map_marker_click, {
    mapdata <- mapdata_rv()
    selected$id <- input$map_marker_click$id
    selected$name <- mapdata[mapdata$siteID == input$map_marker_click$id, "siteName"]
    selected$logger <- mapdata[mapdata$siteID == input$map_marker_click$id, "loggerID"]
    selected$altitude <- mapdata[mapdata$siteID == input$map_marker_click$id, "altitude"]
    selected$startdate <- mapdata[mapdata$siteID == input$map_marker_click$id, "startDate"]
    selected$lat <- mapdata[mapdata$siteID == input$map_marker_click$id, "latitude"]
    selected$lon <- mapdata[mapdata$siteID == input$map_marker_click$id, "longitude"]
    selected$status <- mapdata[mapdata$siteID == input$map_marker_click$id, "status"]
    selected$lastobs <- mapdata[mapdata$siteID == input$map_marker_click$id, "time_lastobs"]
    selected$type <- mapdata[mapdata$siteID == input$map_marker_click$id, "type"]

    if (selected$status == "green") {
      selected$title = paste0(selected$id, " (running)")
    } else if (selected$status == "orange") {
      selected$title = paste0(selected$id, " (late since ", selected$lastobs, " hours)")
    } else {
      selected$title = paste0(selected$id, " (down since ", selected$lastobs, " days)")
    }


    station_data$data <- dbGetQuery(pool,
      'SELECT * FROM stations_machineobservation WHERE "loggerID" = $1 ORDER BY timestamp DESC LIMIT 400',
      params = list(selected$logger)
    ) %>%
      as_tibble() %>%
      dplyr::mutate(timestamp = lubridate::with_tz(as.POSIXct(timestamp,
                     tz = timezone_stationdata), tz = timezone_country))


    print(station_data$data)
    showModal(modalDialog(style = "text-align:center;", tabsetPanel(
      if (any(!is.na(station_data$data$Charge_Battery))) {
        tabPanel(
          "Graph",
          checkboxGroupInput(
            "var",
            label = h3(paste0(selected$title)),
            inline = TRUE,
            choices = list(
              "Temperature" = "ta",
              "Relative Humidity" = "rh",
              "Pressure" = "p",
              "PM2.5" = "PM25",
              "PM10" = "PM10",
              "Solar" = "U_Solar",
              "Signal" = "signalStrength",
              "Voltage Battery" = "U_Battery",
              "Box Temperature" = "logger_ta",
              "Box Relative Humidity" = "logger_rh",
              "Charge Battery" = "Charge_Battery",
              "Temperature Battery" = "Temp_Battery",
              "Voltage Battery 1" = "U_Battery1",
              "Compass" = "compass",
              "Lightning Count" = "lightning_count",
              "Lightning Distance" = "lightning_dist",
              "Precipitation" = "pr",
              "Radiation" = "rad",
              "Wind Speed" = "wind_speed",
              "Wind Direction" = "wind_dir",
              "Wind Gust" = "wind_gust",
              "Wind Speed East" = "wind_speed_E",
              "Wind Speed North" = "wind_speed_N",
              "Vapour Pressure" = "vapour_press",
              "Temperature Soil 10 cm" = "ts10cm",
              "Tilt X" = "tilt_x",
              "Tilt Y" = "tilt_y",
              "Temperature Humidity Sensor" = "Temp_Humisens"
            ),
            selected = c("ta")
          ),
          alignCenter(
            dateRangeInput(
              "range",
              "Date range:",
              start = Sys.Date() - lubridate::days(4),
              end = Sys.Date(),
              min = Sys.Date() - lubridate::days(50),
              max = Sys.Date()
            )
          ),
          plotlyOutput("plot", height = "35vh")
        )
      } else if (selected$type != "WWCS") {
        tabPanel(
          "Graph",
          checkboxGroupInput(
            "var",
            label = h3(paste0(selected$title)),
            inline = TRUE,
            choices = list(
              "Temperature" = "ta",
              "Relative Humidity" = "rh",
              "Pressure" = "p",
              "Precipitation" = "pr",
              "Wind Speed" = "wind_speed",
              "Wind Direction" = "wind_dir",
              "Battery" = "U_Battery",
              "Radiation" = "rad"
            ),
            selected = c("ta")
          ),
          alignCenter(
            dateRangeInput(
              "range",
              "Date range:",
              start = Sys.Date() - lubridate::days(4),
              end = Sys.Date(),
              min = Sys.Date() - lubridate::days(50),
              max = Sys.Date()
            )
          ),
          plotlyOutput("plot", height = "35vh")
        )
      } else {
        tabPanel(
          "Graph",
          checkboxGroupInput(
            "var",
            label = h3(paste0(selected$title)),
            inline = TRUE,
            choices = list(
              "Temperature" = "ta",
              "Relative Humidity" = "rh",
              "Pressure" = "p",
              "Solar" = "U_Solar",
              "Signal" = "signalStrength",
              "Battery" = "U_Battery",
              "Box Temperature" = "logger_ta",
              "Box Relative Humidity" = "logger_rh"
            ),
            selected = c("ta")
          ),
          alignCenter(
            dateRangeInput(
              "range",
              "Date range:",
              start = Sys.Date() - lubridate::days(4),
              end = Sys.Date(),
              min = Sys.Date() - lubridate::days(50),
              max = Sys.Date()
            )
          ),
          plotlyOutput("plot", height = "35vh")
        )
      },
      if (shinybrowser::get_all_info()$device == "Desktop") {
        tabPanel(
          "Data",
          br(),
          DT::dataTableOutput("table"),
          br(),
          downloadButton('downloadData', 'Download')
        )
      },
      tabPanel(
        "Metadata",
        valueBoxOutput("id"),
        valueBoxOutput("name"),
        valueBoxOutput("alt"),
        valueBoxOutput("sdate"),
        valueBoxOutput("lat"),
        valueBoxOutput("lng")
      ),
      if (shinybrowser::get_all_info()$device == "Desktop") {
        tabPanel("Maintenance",
                 h3(paste0(selected$title)),
                 plotlyOutput("plot_maintenance", height = "50vh"))
      } else {
        tabPanel(
          "Maintenance",
          h3(paste0(selected$title)),
          plotlyOutput(
            "plot_maintenance",
            height = "50vh",
            width = "100%"
          )
        )
      }
    )))
  })


  # ------------------------------- Value Boxes

  output$id <- renderValueBox({
    valueBox(paste0(selected$id), paste('Station'), color = "teal")
  })

  output$name <- renderValueBox({
    valueBox(paste0(selected$name), paste('Location Name'), color = "teal")
  })
  output$alt <- renderValueBox({
    valueBox(paste0(selected$altitude, " m"), paste('Altitude'), color = "teal")
  })

  output$sdate <- renderValueBox({
    valueBox(paste0(selected$startdate), paste('Start Date'), color = "teal")
  })

  output$lat <- renderValueBox({
    valueBox(paste0(selected$lat), paste('Latitude'), color = "teal")
  })

  output$lng <- renderValueBox({
    valueBox(paste0(selected$lon), paste('Longitude'))
  })


  # ------------------------------- Plot of observations data

  output$plot <- renderPlotly({
    req(!is.null(station_data$data))
    data <- station_data$data
    plot_observations(data, id = selected$id, var = input$var)
  })

  output$plot_maintenance <- renderPlotly({
    req(!is.null(station_data$data))
    data <- station_data$data
    print(data)
    plot_maintenance(data,
                     id = selected$id,
                     desktop = shinybrowser::get_all_info()$device == "Desktop")
  })

  output$table <- DT::renderDataTable({
    req(!is.null(station_data$data))
    table <- station_data$data %>%
      dplyr::select(-c("loggerID", "received")) %>%
      dplyr::select(tidyselect::where(~ sum(!is.na(.x)) > 0))
    DT::datatable(table)
  })


  output$downloadData <- downloadHandler(
    filename = function() {
      paste('data-', Sys.Date(), '.csv', sep = '')
    },
    content = function(file) {
      table <- station_data$data %>%
        dplyr::select(-c("loggerID", "received")) %>%
        dplyr::select(tidyselect::where(~ sum(!is.na(.x)) > 0))
      write.csv(table, file)
    }
  )


  # ------------------------------- Add markers and adjust zoom level depending on device

  reactive({
    if (shinybrowser::get_all_info()$device == "Desktop") {
      leafletProxy("map") %>%
        setView(lng = setlon,
                lat = setlat,
                zoom = 7) # Zoom level for larger devices
    }
  })

}

# Run the Shiny app
shinyApp(ui, server)
