//! Memory for decoded audio, taken from the system and given straight back.
//!
//! A track is decoded into RAM (see [`crate::decode`]): a 24/192 file fills a 256 MB window,
//! the blind test's upsampled versions hundreds of MB more. From the ordinary allocator, that
//! memory stayed with the process after the track was let go of: macOS kept a 24/192 track's
//! ~195 MB as free "Malloc Small" pages, so the app looked as big after "Stop" as while it
//! played, and asking it to give them back (`malloc_zone_pressure_relief`) returned nothing.
//! Blocks mapped from the system directly go back the moment they are freed, on every
//! platform. They come zeroed, and pages never written aren't backed by memory at all.

use std::alloc::{Layout, handle_alloc_error};
use std::ops::{Deref, DerefMut};
use std::ptr::NonNull;

/// Element types a block may hold: plain numbers whose all-zero bytes are a valid zero.
pub(crate) trait Plain: Copy + 'static {}
impl Plain for f32 {}
impl Plain for u8 {}

/// `len` elements of `T` in memory of their own, mapped from the system and unmapped on drop.
pub(crate) struct Block<T: Plain> {
    ptr: NonNull<T>,
    len: usize,
}

// SAFETY: a block owns its memory outright, like a Box<[T]>.
unsafe impl<T: Plain + Send> Send for Block<T> {}
unsafe impl<T: Plain + Sync> Sync for Block<T> {}

impl<T: Plain> Block<T> {
    /// `len` zeros. Out of memory ends the process, as a failed `vec!` does.
    pub(crate) fn zeroed(len: usize) -> Self {
        assert!(len > 0, "an empty block");
        let layout = Layout::array::<T>(len).expect("block size");
        // SAFETY: a fresh mapping of `layout.size()` bytes, nothing else involved.
        let p = unsafe { os::map(layout.size()) };
        match NonNull::new(p as *mut T) {
            Some(ptr) => Self { ptr, len },
            None => handle_alloc_error(layout),
        }
    }

    /// Hands the memory over as a raw pointer; [`Block::from_raw`] takes it back.
    pub(crate) fn into_raw(self) -> *mut T {
        let p = self.ptr.as_ptr();
        std::mem::forget(self);
        p
    }

    /// # Safety
    /// `ptr` came from [`Block::into_raw`] of a block of exactly `len` elements, and nothing
    /// else uses it any more.
    pub(crate) unsafe fn from_raw(ptr: *mut T, len: usize) -> Self {
        Self { ptr: NonNull::new(ptr).expect("a block pointer"), len }
    }
}

impl<T: Plain> Deref for Block<T> {
    type Target = [T];
    fn deref(&self) -> &[T] {
        // SAFETY: `len` initialised (zeroed) elements, owned by this block.
        unsafe { std::slice::from_raw_parts(self.ptr.as_ptr(), self.len) }
    }
}

impl<T: Plain> DerefMut for Block<T> {
    fn deref_mut(&mut self) -> &mut [T] {
        // SAFETY: as in `deref`, and `&mut self` makes the access exclusive.
        unsafe { std::slice::from_raw_parts_mut(self.ptr.as_ptr(), self.len) }
    }
}

/// Equal contents (as a `Box<[T]>` compares).
impl<T: Plain + PartialEq> PartialEq for Block<T> {
    fn eq(&self, other: &Self) -> bool {
        **self == **other
    }
}

impl<T: Plain> Drop for Block<T> {
    fn drop(&mut self) {
        // SAFETY: mapped in `zeroed` with this very size; the block is the only owner.
        unsafe { os::unmap(self.ptr.as_ptr() as *mut u8, self.len * size_of::<T>()) }
    }
}

#[cfg(unix)]
mod os {
    /// Null when the system has no memory to give.
    pub unsafe fn map(bytes: usize) -> *mut u8 {
        // SAFETY: an anonymous private mapping: no file, no address of ours.
        let p = unsafe {
            libc::mmap(std::ptr::null_mut(), bytes, libc::PROT_READ | libc::PROT_WRITE, libc::MAP_PRIVATE | libc::MAP_ANON, -1, 0)
        };
        if p == libc::MAP_FAILED { std::ptr::null_mut() } else { p as *mut u8 }
    }

    pub unsafe fn unmap(p: *mut u8, bytes: usize) {
        // SAFETY: the caller's: `p` is a whole mapping of `bytes` from `map`.
        unsafe { libc::munmap(p as *mut libc::c_void, bytes) };
    }
}

#[cfg(windows)]
mod os {
    use windows::Win32::System::Memory::{MEM_COMMIT, MEM_RELEASE, MEM_RESERVE, PAGE_READWRITE, VirtualAlloc, VirtualFree};

    /// Null when the system has no memory to give.
    pub unsafe fn map(bytes: usize) -> *mut u8 {
        // SAFETY: fresh committed pages, zeroed by the system.
        unsafe { VirtualAlloc(None, bytes, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE) as *mut u8 }
    }

    pub unsafe fn unmap(p: *mut u8, _bytes: usize) {
        // SAFETY: the caller's: `p` is the base of a reservation from `map` (MEM_RELEASE
        // frees all of it and takes no size).
        let _ = unsafe { VirtualFree(p as *mut _, 0, MEM_RELEASE) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_block_starts_zeroed_and_keeps_what_is_written() {
        let mut b = Block::<f32>::zeroed(100_000);
        assert!(b.iter().all(|&v| v == 0.0));
        b[99_999] = 0.5;
        let p = b.into_raw();
        // SAFETY: just made from a block of this length.
        let b = unsafe { Block::from_raw(p, 100_000) };
        assert_eq!(b[99_999], 0.5);
        assert_eq!(Block::<u8>::zeroed(3).len(), 3);
    }
}
