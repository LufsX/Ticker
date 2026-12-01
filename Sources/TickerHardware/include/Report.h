#ifndef TICKER_REPORT_H
#define TICKER_REPORT_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct TickerReport TickerReport;
typedef struct {
    double cpuMW, gpuMW, aneMW;
    double eMHz, pMHz, gpuPercent;
} ReportReading;

/* Use each handle on one serial queue. Missing metrics are NAN. The first
 * read after creation or reset establishes the interval for power and MHz.
 * GPU percentage is an instantaneous driver statistic. NULL is safe. */
TickerReport *ticker_report_create(void);
ReportReading ticker_report_read(TickerReport *handle);
void ticker_report_reset(TickerReport *handle);
void ticker_report_destroy(TickerReport *handle);

#ifdef __cplusplus
}
#endif
#endif
