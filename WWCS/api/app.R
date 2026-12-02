library(shiny)
library(leaflet)
library(httr)
library(jsonlite)
library(RPostgres)
library(pool)
library(tidyverse)
library(shiny.i18n)
library(lubridate)

# PREPARE GLOBAL PARAMETERS
# ------------------------------------------------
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

# Read administrative areas
bd <- sf::st_read(
  paste0(ROOT_DIR, "/WWCS/boundaries/gadm41_", gadm0, "_2.shp"),
  as_tibble = TRUE
) %>%
  dplyr::rename(district = NAME_2) %>%
  dplyr::select(c(district, geometry))
if (gadm0 == "TJK") bd$district[14] <- "Rudaki2"

mask <- readRDS(file.path(ROOT_DIR, "WWCS/boundaries/mask.rds"))

# PREPARE UI
# ------------------------------------------------

ui <- fluidPage(
  # Add favicon
  tags$head(
    tags$link(rel = "shortcut icon", href = "api_favicon.ico")
  ),
  tags$style(type = "text/css", "#map {height: calc(60vh) !important;}; "),
  column(width = 7,
         titlePanel("Weather, Water, and Climate Service Data Retrieval"),
         h4("Select a point on the map"),
         leafletOutput("map"),
         textOutput("lat"),
         textOutput("lng"),
         selectInput("selected_api", label = "Select Service", choices = c("Weather Forecast Station", "Weather Forecast Map", 
                                                                           "Station Observation", "Early Warning", "Irrigation Advice",
                                                                           "Planting Advice", "Harvest Advice"), selected = "Weather Forecast Station"),
         dateInput("selected_date", label = "Select a date", value = Sys.Date() - days(1))
  ),
  column(width = 5,
         titlePanel("API Data"),
         h4("API GET Request"),
         mainPanel(width = 12,
                   verbatimTextOutput("api_request")
         ), 
         h4("API Response"),
         mainPanel(width = 12,
                   verbatimTextOutput("api_response")
         )
  )
)

# PREPARE SERVER
# ------------------------------------------------

server <- function(input, output, session) {
  
  # Initialize reactive values
  
  rv <- reactiveValues(
    clickLat = setlat,
    clickLng = setlon
  )
  
  selected <- reactiveValues(id = dashboard_default_station, 
                             name = dashboard_default_station)
  
  request <- reactiveValues(url = NULL)
  
  sites <- reactive({ 
    input$selected_api
    
    if (input$selected_api == "Weather Forecast Station") {
      dbReadTable(pool, "core_site") %>% dplyr::rename(siteID = site_id) %>%
        dplyr::filter(forecast == 1)
    } else if (input$selected_api == "Weather Forecast Map") {
      dbReadTable(pool, "core_site") %>% dplyr::rename(siteID = site_id) %>%
        dplyr::filter(forecast == 1)
      } else if (input$selected_api == "Station Observation") {
        dbReadTable(pool, "core_site") %>% dplyr::rename(siteID = site_id)
    } else if (input$selected_api == "Early Warning") {
      dbReadTable(pool, "core_site") %>% dplyr::rename(siteID = site_id) %>%
        dplyr::filter(coldwave == 1)
    } else if (input$selected_api == "Irrigation Advice") {
      dbReadTable(pool, "core_site") %>% dplyr::rename(siteID = site_id) %>%
        dplyr::filter(irrigation == 1)
    } else if (input$selected_api == "Planting Advice") {
      dbReadTable(pool, "core_site") %>% dplyr::rename(siteID = site_id) %>%
        dplyr::filter(planting == 1)
    } else if (input$selected_api == "Harvest Advice") {
        dbReadTable(pool, "core_site") %>% dplyr::rename(siteID = site_id) %>%
          dplyr::filter(harvest == 1)
    }
  })

  # Render the leaflet map
  output$map <- renderLeaflet({
    leaflet(data = sites(), options = leafletOptions(minZoom = 7, maxZoom = 17)) %>%
      setView(lng = setlon,
              lat = setlat,
              zoom = 7) %>%
      addTiles(group = "Street View") %>%
      addProviderTiles("Esri.WorldImagery", group = "Satellite") %>%
      addLayersControl(
        baseGroups = c("Satellite","Street View"),
        options = layersControlOptions(collapsed = FALSE)) %>%
      addPolygons(data = mask, color = "black", fillColor = "white", fillOpacity = 1, weight = 2) %>%
      addPolygons(layerId = as.character(bd$district), label = as.character(bd$district), data = bd$geometry, fillOpacity = 0, color = "black", weight = 2) %>%
      addAwesomeMarkers(
        lng = ~longitude,
        lat = ~latitude,
        label = ~siteID,
        layerId = ~siteID,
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
  })
  
  # Update the reactive values when a point is clicked on the map
  observeEvent(input$map_click, {
    click <- input$map_click
    rv$clickLat <- click$lat
    rv$clickLng <- click$lng
  })
  
  # Display the latitude and longitude values
  output$lat <- renderText({
    paste("Latitude: ", rv$clickLat)
  })
  output$lng <- renderText({
    paste("Longitude: ", rv$clickLng)
  })
  
  output$siteid <- renderText({
    paste("SiteID: ", selected$id)
  })
  
  # Create a reactive value to store the selected siteID
  
  observeEvent(input$map_marker_click, {
    selected$id <- input$map_marker_click$id
    selected$name <- input$map_marker_click$id
  })
  
  observeEvent(input$map_marker_click, {
    selected$id <- input$map_marker_click$id
    selected$name <- input$map_marker_click$id
  })
  
  observeEvent(input$map_shape_click, {
    selected$name <- input$map_shape_click$id
  })
  
  # Display the API request
  
  output$api_request <- renderText({
    if (input$selected_api == "Weather Forecast Station") {
      request$url <- paste("https://", wwcs_domain, "/services/forecast6h?stationID=", selected$id, "&date=", input$selected_date, sep = "")
    } else if (input$selected_api == "Weather Forecast Map") {
      request$url <- paste("https://", wwcs_domain,"/services/map?lat=", rv$clickLat, "&lon=", rv$clickLng, sep = "")
    } else if (input$selected_api == "Station Observation") {
      request$url <- paste("https://", wwcs_domain,"/observations?stationID=", selected$id, sep = "")
    } else if (input$selected_api == "Early Warning") {
      request$url <- paste("https://", wwcs_domain,"/services/warning?Name=", selected$name, "&date=", input$selected_date, "&type=heat", sep = "")
    } else if (input$selected_api == "Irrigation Advice") {
      request$url <- paste("https://", wwcs_domain,"/services/irrigationNeed?siteID=", selected$id, "&date=", input$selected_date, sep = "")
    } else if (input$selected_api == "Planting Advice") {
      request$url <- paste("https://", wwcs_domain,"/services/planting?stationID=", selected$id, "&date=", input$selected_date, sep = "")
    } else if (input$selected_api == "Harvest Advice") {
      request$url <- paste("https://", wwcs_domain,"/services/harvest?stationID=", selected$id, "&date=", input$selected_date, sep = "")
    }

    print(request$url)
  })

  
  # Display the API data
  output$api_response <- renderPrint({
  
    response <- GET(request$url)

    if (http_status(response)$category == "Success") {
        data <- content(response, "text")
    } else {
        data <- print("Unable to retrieve data from the selected API.")
    }
    
    if (!is.null(data)) {
      pretty_json <- toJSON(fromJSON(data), pretty = TRUE)
      cat(pretty_json)
    } else {
      cat("Unable to retrieve data from the selected API.")
    }
  })
}

# Run the Shiny app
shinyApp(ui, server)
