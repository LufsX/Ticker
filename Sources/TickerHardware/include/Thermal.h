#ifndef TICKER_THERMAL_H
#define TICKER_THERMAL_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct TickerThermal TickerThermal;
typedef struct {
    double cpuC, gpuC, socC, aneC;
    double fanRPM, fanMin, fanMax, fanTarget;
    int fanCount;
} ThermalReading;

/* Use each handle on one serial queue. Temperatures are group means in °C.
 * Fan speeds describe fan 0 in RPM. Missing doubles are NAN, and fanCount
 * is zero when fan telemetry is unavailable. Read and destroy accept NULL. */
TickerThermal *ticker_thermal_create(void);
ThermalReading ticker_thermal_read(TickerThermal *handle);
void ticker_thermal_destroy(TickerThermal *handle);

#ifdef __cplusplus
}
#endif
#endif
