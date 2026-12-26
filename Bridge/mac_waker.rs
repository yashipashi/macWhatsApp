//! Use an account-specific dispatch source for AppKit. Keep Fastframe's usual
//! behavior for the headless tests that construct Waker::default().
use std::{ffi::c_void, ptr::NonNull, sync::Arc};

unsafe extern "C" {
    fn dispatch_retain(object: *mut c_void);
    fn dispatch_release(object: *mut c_void);
    fn dispatch_source_merge_data(source: *mut c_void, value: usize);
}

#[derive(Debug)]
struct Signal(NonNull<c_void>);

// SAFETY: dispatch sources support concurrent merges and retain/release.
// The source belongs to this Arc until the last worker clone goes away.
unsafe impl Send for Signal {}
unsafe impl Sync for Signal {}

impl Drop for Signal {
    fn drop(&mut self) {
        unsafe { dispatch_release(self.0.as_ptr()) };
    }
}

#[derive(Default, Clone, Debug)]
pub struct Waker {
    shell: fastframe_shell::Waker,
    signal: Option<Arc<Signal>>,
}

impl Waker {
    /// SAFETY: a non-null pointer must be a live DATA_ADD dispatch source.
    pub(crate) unsafe fn native(source: *mut c_void) -> Self {
        let signal = NonNull::new(source).map(|ptr| {
            unsafe { dispatch_retain(ptr.as_ptr()) };
            Arc::new(Signal(ptr))
        });
        Self { signal, ..Self::default() }
    }

    pub fn wake(&self) {
        if let Some(signal) = &self.signal {
            unsafe { dispatch_source_merge_data(signal.0.as_ptr(), 1) };
        } else {
            self.shell.wake();
        }
    }
}

impl std::ops::Deref for Waker {
    type Target = fastframe_shell::Waker;
    fn deref(&self) -> &Self::Target { &self.shell }
}
