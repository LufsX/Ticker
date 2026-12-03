#![cfg_attr(not(test), no_std)]

mod darwin;
mod ports;
mod process_guard;
mod processes;
mod report;
mod thermal;

#[cfg(not(test))]
#[panic_handler]
fn panic(_info: &core::panic::PanicInfo<'_>) -> ! {
    unsafe extern "C" {
        fn abort() -> !;
    }
    unsafe { abort() }
}
