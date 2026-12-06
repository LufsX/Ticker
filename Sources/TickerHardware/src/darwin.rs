use core::ffi::{CStr, c_char, c_int, c_long, c_void};
use core::mem::{align_of, size_of};
use core::ptr::{self, NonNull, null};
use core::slice;

pub type CfRef = *const c_void;
pub type CfMutRef = *mut c_void;
pub type CfIndex = c_long;
pub type IoHandle = u32;

const UTF8: u32 = 0x0800_0100;
const RTLD_LAZY: c_int = 0x1;
const RTLD_LOCAL: c_int = 0x4;
pub const RTLD_DEFAULT: *mut c_void = (-2isize) as *mut c_void;

#[repr(C)]
pub struct CfArrayCallbacks {
    version: CfIndex,
    retain: Option<unsafe extern "C" fn(CfRef, CfRef) -> CfRef>,
    release: Option<unsafe extern "C" fn(CfRef, CfRef)>,
    copy_description: Option<unsafe extern "C" fn(CfRef) -> CfRef>,
    equal: Option<unsafe extern "C" fn(CfRef, CfRef) -> u8>,
}

#[repr(C)]
pub struct CfDictionaryKeyCallbacks {
    callbacks: CfArrayCallbacks,
    hash: Option<unsafe extern "C" fn(CfRef) -> usize>,
}

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    pub static kCFTypeArrayCallBacks: CfArrayCallbacks;
    pub static kCFTypeDictionaryKeyCallBacks: CfDictionaryKeyCallbacks;
    pub static kCFTypeDictionaryValueCallBacks: CfArrayCallbacks;
    fn CFRetain(value: CfRef) -> CfRef;
    fn CFRelease(value: CfRef);
    pub fn CFGetTypeID(value: CfRef) -> usize;
    fn CFEqual(left: CfRef, right: CfRef) -> u8;
    pub fn CFArrayGetTypeID() -> usize;
    pub fn CFArrayGetCount(array: CfRef) -> CfIndex;
    pub fn CFArrayGetValueAtIndex(array: CfRef, index: CfIndex) -> CfRef;
    pub fn CFArrayCreateMutable(
        allocator: CfRef,
        capacity: CfIndex,
        callbacks: *const CfArrayCallbacks,
    ) -> CfMutRef;
    pub fn CFArrayAppendValue(array: CfMutRef, value: CfRef);
    pub fn CFDictionaryGetTypeID() -> usize;
    pub fn CFDictionaryGetValue(dictionary: CfRef, key: CfRef) -> CfRef;
    pub fn CFDictionaryCreate(
        allocator: CfRef,
        keys: *const CfRef,
        values: *const CfRef,
        count: CfIndex,
        key_callbacks: *const CfDictionaryKeyCallbacks,
        value_callbacks: *const CfArrayCallbacks,
    ) -> CfRef;
    pub fn CFDictionaryCreateMutableCopy(
        allocator: CfRef,
        capacity: CfIndex,
        dictionary: CfRef,
    ) -> CfMutRef;
    pub fn CFDictionarySetValue(dictionary: CfMutRef, key: CfRef, value: CfRef);
    pub fn CFDataGetTypeID() -> usize;
    pub fn CFDataGetLength(data: CfRef) -> CfIndex;
    pub fn CFDataGetBytePtr(data: CfRef) -> *const u8;
    pub fn CFNumberGetTypeID() -> usize;
    pub fn CFNumberCreate(allocator: CfRef, number_type: CfIndex, value: *const c_void) -> CfRef;
    pub fn CFNumberGetValue(number: CfRef, number_type: CfIndex, value: *mut c_void) -> u8;
    pub fn CFStringGetTypeID() -> usize;
    fn CFStringCreateWithCString(allocator: CfRef, value: *const c_char, encoding: u32) -> CfRef;
    fn CFStringGetCString(value: CfRef, buffer: *mut c_char, max: CfIndex, encoding: u32) -> u8;
    pub fn CFStringGetLength(value: CfRef) -> CfIndex;
    pub fn CFStringGetCharacterAtIndex(value: CfRef, index: CfIndex) -> u16;
    pub fn CFStringHasPrefix(value: CfRef, prefix: CfRef) -> u8;
}

pub struct CfObject(NonNull<c_void>);

impl CfObject {
    #[inline]
    pub unsafe fn from_owned(value: CfRef) -> Option<Self> {
        NonNull::new(value.cast_mut()).map(Self)
    }

    #[inline]
    pub unsafe fn retain(value: CfRef) -> Option<Self> {
        if value.is_null() {
            return None;
        }
        unsafe { Self::from_owned(CFRetain(value)) }
    }

    pub fn string(value: &CStr) -> Option<Self> {
        unsafe { Self::from_owned(CFStringCreateWithCString(null(), value.as_ptr(), UTF8)) }
    }

    #[inline]
    pub fn as_ref(&self) -> CfRef {
        self.0.as_ptr()
    }

    #[inline]
    pub fn as_mut_ptr(&self) -> CfMutRef {
        self.0.as_ptr()
    }

    #[inline]
    pub unsafe fn equals(&self, value: CfRef) -> bool {
        !value.is_null() && (self.as_ref() == value || unsafe { CFEqual(self.as_ref(), value) != 0 })
    }

    pub fn copy_string(&self, buffer: &mut [u8]) -> bool {
        unsafe {
            CFGetTypeID(self.as_ref()) == CFStringGetTypeID()
                && CFStringGetCString(
                    self.as_ref(),
                    buffer.as_mut_ptr().cast(),
                    buffer.len() as CfIndex,
                    UTF8,
                ) != 0
        }
    }
}

impl Drop for CfObject {
    #[inline]
    fn drop(&mut self) {
        unsafe { CFRelease(self.as_ref()) }
    }
}

#[link(name = "IOKit", kind = "framework")]
unsafe extern "C" {
    static kIOMainPortDefault: IoHandle;
    fn IOServiceMatching(name: *const c_char) -> CfMutRef;
    fn IOServiceNameMatching(name: *const c_char) -> CfMutRef;
    fn IOServiceGetMatchingService(port: IoHandle, matching: CfRef) -> IoHandle;
    fn IOObjectRelease(object: IoHandle) -> c_int;
    fn IORegistryEntryCreateCFProperty(
        entry: IoHandle,
        key: CfRef,
        allocator: CfRef,
        options: u32,
    ) -> CfRef;
    pub fn IOServiceOpen(
        service: IoHandle,
        owner: IoHandle,
        kind: u32,
        connection: *mut IoHandle,
    ) -> c_int;
    pub fn IOServiceClose(connection: IoHandle) -> c_int;
    pub fn IOConnectCallStructMethod(
        connection: IoHandle,
        selector: u32,
        input: *const c_void,
        input_size: usize,
        output: *mut c_void,
        output_size: *mut usize,
    ) -> c_int;
}

pub struct IoService(pub IoHandle);

impl IoService {
    pub fn matching(class: &CStr) -> Option<Self> {
        unsafe { Self::from_matching(IOServiceMatching(class.as_ptr())) }
    }

    pub fn name_matching(name: &CStr) -> Option<Self> {
        unsafe { Self::from_matching(IOServiceNameMatching(name.as_ptr())) }
    }

    unsafe fn from_matching(matching: CfMutRef) -> Option<Self> {
        if matching.is_null() {
            return None;
        }
        let service = unsafe { IOServiceGetMatchingService(kIOMainPortDefault, matching) };
        (service != 0).then_some(Self(service))
    }

    #[inline]
    pub fn property(&self, key: &CfObject) -> Option<CfObject> {
        unsafe {
            CfObject::from_owned(IORegistryEntryCreateCFProperty(
                self.0,
                key.as_ref(),
                null(),
                0,
            ))
        }
    }
}

impl Drop for IoService {
    #[inline]
    fn drop(&mut self) {
        unsafe { IOObjectRelease(self.0) };
    }
}

unsafe extern "C" {
    fn dlopen(path: *const c_char, flags: c_int) -> *mut c_void;
    pub fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
    fn dlclose(handle: *mut c_void) -> c_int;
    fn __error() -> *mut c_int;
    static mach_task_self_: IoHandle;
    pub fn getpid() -> i32;
    pub fn getuid() -> u32;
    pub fn geteuid() -> u32;
    pub fn malloc(size: usize) -> *mut c_void;
    fn realloc(ptr: *mut c_void, size: usize) -> *mut c_void;
    pub fn free(ptr: *mut c_void);
    pub fn malloc_zone_pressure_relief(zone: *mut c_void, goal: usize) -> usize;
}

#[inline]
pub fn task_self() -> IoHandle {
    unsafe { mach_task_self_ }
}

#[inline]
pub fn errno() -> c_int {
    unsafe { *__error() }
}

#[inline]
pub fn clear_errno() {
    unsafe { *__error() = 0 };
}

pub struct Library(NonNull<c_void>);

impl Library {
    pub fn open(path: &CStr) -> Option<Self> {
        NonNull::new(unsafe { dlopen(path.as_ptr(), RTLD_LAZY | RTLD_LOCAL) }).map(Self)
    }

    #[inline]
    pub fn symbol_address(&self, symbol: &CStr) -> Option<NonNull<c_void>> {
        NonNull::new(unsafe { dlsym(self.0.as_ptr(), symbol.as_ptr()) })
    }
}

macro_rules! symbol {
    ($library:expr, $name:literal, $signature:ty) => {
        $library.symbol_address($name).map(|address| unsafe {
            core::mem::transmute::<*mut core::ffi::c_void, $signature>(address.as_ptr())
        })
    };
}
pub(crate) use symbol;

macro_rules! default_symbol {
    ($name:literal, $signature:ty) => {
        core::ptr::NonNull::new(unsafe {
            $crate::darwin::dlsym($crate::darwin::RTLD_DEFAULT, $name.as_ptr())
        })
        .map(|address| unsafe {
            core::mem::transmute::<*mut core::ffi::c_void, $signature>(address.as_ptr())
        })
    };
}
pub(crate) use default_symbol;

impl Drop for Library {
    #[inline]
    fn drop(&mut self) {
        unsafe { dlclose(self.0.as_ptr()) };
    }
}

/// Minimal `libSystem` buffer so `TickerHardware` avoids pulling in `alloc::raw_vec`.
pub struct RawBuf<T> {
    ptr: NonNull<T>,
    len: usize,
    cap: usize,
}

impl<T> RawBuf<T> {
    pub const fn new() -> Self {
        const {
            assert!(align_of::<T>() <= 16);
            assert!(size_of::<T>() > 0);
        }
        Self {
            ptr: NonNull::dangling(),
            len: 0,
            cap: 0,
        }
    }

    pub fn reserve_total(&mut self, needed: usize) -> bool {
        if needed <= self.cap {
            return true;
        }
        let Some(bytes) = needed.checked_mul(size_of::<T>()) else {
            return false;
        };
        let raw = if self.cap == 0 {
            unsafe { malloc(bytes) }
        } else {
            unsafe { realloc(self.ptr.as_ptr().cast(), bytes) }
        };
        let Some(ptr) = NonNull::new(raw.cast::<T>()) else {
            return false;
        };
        self.ptr = ptr;
        self.cap = needed;
        true
    }

    #[inline]
    pub fn push(&mut self, value: T) -> bool {
        if self.len == self.cap {
            let next = if self.cap == 0 { 8 } else { self.cap.saturating_mul(2) };
            if next <= self.len || !self.reserve_total(next) {
                return false;
            }
        }
        unsafe { self.ptr.as_ptr().add(self.len).write(value) };
        self.len += 1;
        true
    }

    #[inline]
    pub fn clear(&mut self) {
        for i in 0..self.len {
            unsafe { ptr::drop_in_place(self.ptr.as_ptr().add(i)) };
        }
        self.len = 0;
    }

    #[inline]
    pub unsafe fn set_len(&mut self, len: usize) {
        self.len = len;
    }

    #[inline]
    pub fn as_mut_ptr(&mut self) -> *mut T {
        self.ptr.as_ptr()
    }

    #[inline]
    pub const fn cap(&self) -> usize {
        self.cap
    }

    #[inline]
    pub fn as_slice(&self) -> &[T] {
        unsafe { slice::from_raw_parts(self.ptr.as_ptr(), self.len) }
    }

    #[inline]
    pub fn as_mut_slice(&mut self) -> &mut [T] {
        unsafe { slice::from_raw_parts_mut(self.ptr.as_ptr(), self.len) }
    }
}

impl<T> Drop for RawBuf<T> {
    fn drop(&mut self) {
        self.clear();
        if self.cap != 0 {
            unsafe { free(self.ptr.as_ptr().cast()) };
        }
    }
}

#[inline]
pub unsafe fn drop_handle<T>(handle: *mut T) {
    if !handle.is_null() {
        unsafe {
            ptr::drop_in_place(handle);
            free(handle.cast());
        }
    }
}

#[inline]
pub fn into_handle<T>(handle: T) -> *mut T {
    const { assert!(align_of::<T>() <= 16) };
    let allocation = unsafe { malloc(size_of::<T>()) }.cast::<T>();
    if !allocation.is_null() {
        unsafe { allocation.write(handle) };
    }
    allocation
}

pub mod proc;
