file(GLOB core ${CMAKE_CURRENT_LIST_DIR}/../../core/*.c)
idf_component_register(SRCS station_main.c lines.c radio.c page.c ${core} INCLUDE_DIRS . ../../core
  REQUIRES nvs_flash esp_wifi esp_netif esp_event bt fatfs wear_levelling app_update esp_http_server mbedtls esp_driver_gpio esp_driver_tsens esp_timer spi_flash esp_app_format bootloader_support)
target_compile_options(${COMPONENT_LIB} PRIVATE -Wno-misleading-indentation -Wno-format-truncation)
if(DEFINED STATION_BUILD)
  target_compile_definitions(${COMPONENT_LIB} PRIVATE STATION_NUMBER=${STATION_BUILD})
else()
  target_compile_definitions(${COMPONENT_LIB} PRIVATE STATION_NUMBER=1)
endif()
