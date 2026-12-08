//! Linux usbfs: the kernel interface under Android's `UsbDeviceConnection`, driven straight
//! from the device's file descriptor.
//!
//! The structures and ioctl numbers come from the kernel's UAPI header
//! `include/uapi/linux/usbdevice_fs.h`, written out here because neither libc nor std has
//! them. Their layout depends on the pointer width: armeabi-v7a (and x86) apps are 32-bit even
//! on a 64-bit kernel, which then takes the `*32` variants of the same ioctls (same numbers,
//! same 32-bit layouts) through its compat layer. So every structure with a pointer is generic
//! over the pointer type, and the tests check both widths against the sizes the header gives,
//! on any host. Every Android ABI (arm, arm64, x86, x86_64) uses the asm-generic ioctl
//! encoding.
//!
//! The ABI part builds everywhere (the stream's tests use it with a fake device); the
//! [`Usbfs`] transport itself only on Linux and Android.

use std::ffi::c_void;
use std::mem::size_of;
use std::ptr::NonNull;

#[cfg(any(target_os = "android", target_os = "linux"))]
pub use sys::Usbfs;

/// Linux errno values (asm-generic `errno-base.h` / `errno.h`: the same on every Android ABI).
/// Ours rather than libc's so the logic that reads them is tested on any host; checked against
/// libc where it exists.
pub mod errno {
    pub const EPERM: i32 = 1;
    pub const ENOENT: i32 = 2;
    pub const EINTR: i32 = 4;
    pub const EACCES: i32 = 13;
    pub const EAGAIN: i32 = 11;
    pub const EBUSY: i32 = 16;
    pub const EXDEV: i32 = 18;
    pub const ENODEV: i32 = 19;
    pub const EINVAL: i32 = 22;
    pub const ENOTTY: i32 = 25;
    pub const EPIPE: i32 = 32;
    pub const ENODATA: i32 = 61;
    pub const EPROTO: i32 = 71;
    pub const ECONNRESET: i32 = 104;
    pub const ESHUTDOWN: i32 = 108;
    pub const ETIMEDOUT: i32 = 110;
}

#[cfg(any(target_os = "android", target_os = "linux"))]
const _: () = {
    use errno::*;
    assert!(EPERM == libc::EPERM && EACCES == libc::EACCES);
    assert!(EINTR == libc::EINTR && ENOENT == libc::ENOENT && EAGAIN == libc::EAGAIN && EBUSY == libc::EBUSY);
    assert!(EXDEV == libc::EXDEV && ENODEV == libc::ENODEV && EINVAL == libc::EINVAL && ENOTTY == libc::ENOTTY);
    assert!(EPIPE == libc::EPIPE && ENODATA == libc::ENODATA && EPROTO == libc::EPROTO);
    assert!(ECONNRESET == libc::ECONNRESET && ESHUTDOWN == libc::ESHUTDOWN && ETIMEDOUT == libc::ETIMEDOUT);
};

/// The errnos that mean the device is no longer there: usbfs answers ENODEV once it is
/// disconnected, and URBs killed by the disconnect come back with ESHUTDOWN.
pub fn is_gone(errno: i32) -> bool {
    errno == errno::ENODEV || errno == errno::ESHUTDOWN
}

/// An errno from `op`, as the module's error.
pub fn io_error(op: &'static str, errno: i32) -> super::UsbAudioError {
    if is_gone(errno) { super::UsbAudioError::DeviceGone } else { super::UsbAudioError::Io { op, errno } }
}

// ---------------------------------------------------------------------------------------------
// ioctl numbers
// ---------------------------------------------------------------------------------------------

// asm-generic/ioctl.h: nr in bits 0..8, type in 8..16, size in 16..30, direction in 30..32.
const IOC_NONE: u32 = 0;
const IOC_WRITE: u32 = 1;
const IOC_READ: u32 = 2;

/// `_IOC(dir, 'U', nr, size)`: usbfs's ioctl type is 'U'.
pub const fn ioc(dir: u32, nr: u32, size: usize) -> u32 {
    assert!(size < 1 << 14, "the size field has 14 bits");
    dir << 30 | (size as u32) << 16 | (b'U' as u32) << 8 | nr
}

/// The numbers that depend on a structure with pointers, for a given pointer layout `P`.
pub const fn control_code<P>() -> u32 {
    ioc(IOC_READ | IOC_WRITE, 0, size_of::<CtrlTransferOf<P>>())
}
pub const fn submiturb_code<P>() -> u32 {
    ioc(IOC_READ, 10, size_of::<UrbOf<P>>())
}
pub const fn reapurb_code<P>() -> u32 {
    ioc(IOC_WRITE, 12, size_of::<P>())
}
pub const fn reapurbndelay_code<P>() -> u32 {
    ioc(IOC_WRITE, 13, size_of::<P>())
}
pub const fn ioctl_code<P>() -> u32 {
    ioc(IOC_READ | IOC_WRITE, 18, size_of::<IoctlOf<P>>())
}

type Ptr = *mut c_void;

/// `_IOWR('U', 0, struct usbdevfs_ctrltransfer)`
pub const USBDEVFS_CONTROL: u32 = control_code::<Ptr>();
/// `_IOR('U', 4, struct usbdevfs_setinterface)`
pub const USBDEVFS_SETINTERFACE: u32 = ioc(IOC_READ, 4, size_of::<SetInterface>());
/// `_IOW('U', 8, struct usbdevfs_getdriver)`: the name of the driver bound to an interface
/// (ENODATA when none is).
pub const USBDEVFS_GETDRIVER: u32 = ioc(IOC_WRITE, 8, size_of::<GetDriver>());
/// `_IOR('U', 10, struct usbdevfs_urb)`
pub const USBDEVFS_SUBMITURB: u32 = submiturb_code::<Ptr>();
/// `_IO('U', 11)`: the argument is the URB's address itself.
pub const USBDEVFS_DISCARDURB: u32 = ioc(IOC_NONE, 11, 0);
/// `_IOW('U', 12, void *)`
pub const USBDEVFS_REAPURB: u32 = reapurb_code::<Ptr>();
/// `_IOW('U', 13, void *)`
pub const USBDEVFS_REAPURBNDELAY: u32 = reapurbndelay_code::<Ptr>();
/// `_IOR('U', 15, unsigned int)`
pub const USBDEVFS_CLAIMINTERFACE: u32 = ioc(IOC_READ, 15, size_of::<u32>());
/// `_IOR('U', 16, unsigned int)`
pub const USBDEVFS_RELEASEINTERFACE: u32 = ioc(IOC_READ, 16, size_of::<u32>());
/// `_IOWR('U', 18, struct usbdevfs_ioctl)`: a request to the interface's driver.
pub const USBDEVFS_IOCTL: u32 = ioctl_code::<Ptr>();
/// `_IO('U', 20)`: reset the device on the bus.
pub const USBDEVFS_RESET: u32 = ioc(IOC_NONE, 20, 0);
/// `_IOR('U', 21, unsigned int)`
pub const USBDEVFS_CLEAR_HALT: u32 = ioc(IOC_READ, 21, size_of::<u32>());
/// `_IO('U', 22)`, sent through [`USBDEVFS_IOCTL`]: unbind the kernel driver.
pub const USBDEVFS_DISCONNECT: u32 = ioc(IOC_NONE, 22, 0);
/// `_IO('U', 23)`, sent through [`USBDEVFS_IOCTL`]: let kernel drivers bind again.
pub const USBDEVFS_CONNECT: u32 = ioc(IOC_NONE, 23, 0);
/// `_IOR('U', 27, struct usbdevfs_disconnect_claim)` (Linux 3.15+)
pub const USBDEVFS_DISCONNECT_CLAIM: u32 = ioc(IOC_READ, 27, size_of::<DisconnectClaim>());
/// `_IO('U', 31)` (Linux 4.14+): returns `enum usb_device_speed`.
pub const USBDEVFS_GET_SPEED: u32 = ioc(IOC_NONE, 31, 0);

pub const URB_TYPE_ISO: u8 = 0;
/// `USBDEVFS_URB_ISO_ASAP`: start right after what is queued on the endpoint (or as soon as
/// possible when nothing is), so the stream runs on without gaps between URBs.
pub const URB_ISO_ASAP: u32 = 0x02;
/// usbfs refuses isochronous URBs with more packets than this.
pub const MAX_ISO_PACKETS: usize = 128;
/// `USBDEVFS_DISCONNECT_CLAIM_EXCEPT_DRIVER`: unbind any driver but the one named.
pub const DISCONNECT_CLAIM_EXCEPT_DRIVER: u32 = 0x02;

// `enum usb_device_speed` (include/uapi/linux/usb/ch9.h).
pub const SPEED_LOW: i32 = 1;
pub const SPEED_FULL: i32 = 2;
pub const SPEED_HIGH: i32 = 3;
pub const SPEED_WIRELESS: i32 = 4;
pub const SPEED_SUPER: i32 = 5;
pub const SPEED_SUPER_PLUS: i32 = 6;

// ---------------------------------------------------------------------------------------------
// Structures (usbdevice_fs.h)
// ---------------------------------------------------------------------------------------------

/// `struct usbdevfs_ctrltransfer`: 24 bytes on 64-bit, 16 on 32-bit.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct CtrlTransferOf<P> {
    pub request_type: u8,
    pub request: u8,
    pub value: u16,
    pub index: u16,
    pub length: u16,
    /// Milliseconds.
    pub timeout: u32,
    pub data: P,
}
pub type CtrlTransfer = CtrlTransferOf<Ptr>;

/// `struct usbdevfs_setinterface`
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct SetInterface {
    pub interface: u32,
    pub alt_setting: u32,
}

/// `struct usbdevfs_getdriver`: the driver name is `USBDEVFS_MAXDRIVERNAME + 1` = 256 bytes,
/// NUL-terminated; 260 bytes in all.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct GetDriver {
    pub interface: u32,
    pub driver: [u8; 256],
}

/// `struct usbdevfs_ioctl`: 16 bytes on 64-bit, 12 on 32-bit.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct IoctlOf<P> {
    pub ifno: i32,
    pub ioctl_code: i32,
    pub data: P,
}
pub type Ioctl = IoctlOf<Ptr>;

/// `struct usbdevfs_disconnect_claim`: the driver name is `USBDEVFS_MAXDRIVERNAME + 1` = 256.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct DisconnectClaim {
    pub interface: u32,
    pub flags: u32,
    pub driver: [u8; 256],
}

/// `struct usbdevfs_iso_packet_desc`: 12 bytes everywhere.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct IsoPacketDesc {
    pub length: u32,
    pub actual_length: u32,
    /// A negative errno, as an unsigned int.
    pub status: u32,
}

/// `struct usbdevfs_urb` without its trailing `iso_frame_desc[]`: 56 bytes on 64-bit, 44 on
/// 32-bit. `number_of_packets` shares a union with `stream_id` (bulk streams), same size.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct UrbOf<P> {
    pub kind: u8,
    pub endpoint: u8,
    pub status: i32,
    pub flags: u32,
    pub buffer: P,
    pub buffer_length: i32,
    pub actual_length: i32,
    pub start_frame: i32,
    pub number_of_packets: i32,
    pub error_count: i32,
    pub signr: u32,
    pub usercontext: P,
}
pub type Urb = UrbOf<Ptr>;

/// A URB header with room for the most packets the kernel takes, laid out as the kernel reads
/// it: the descriptors start right where the header ends.
#[repr(C)]
struct UrbBlock {
    urb: Urb,
    iso: [IsoPacketDesc; MAX_ISO_PACKETS],
}

const _: () = {
    assert!(std::mem::offset_of!(UrbBlock, iso) == size_of::<Urb>());
    assert!(size_of::<IsoPacketDesc>() == 12);
    assert!(size_of::<Urb>() == if cfg!(target_pointer_width = "64") { 56 } else { 44 });
    assert!(size_of::<CtrlTransfer>() == if cfg!(target_pointer_width = "64") { 24 } else { 16 });
};

/// The packet descriptors that follow a URB header.
///
/// # Safety
/// `urb` must point to a live URB header followed by at least `number_of_packets` descriptors
/// (an [`IsoUrb`]'s), with nothing else accessing it for `'a`.
pub unsafe fn iso_descs<'a>(urb: *mut Urb) -> &'a mut [IsoPacketDesc] {
    // SAFETY: as the caller promises; the descriptors start right after the header (the
    // offset is asserted above).
    unsafe {
        let n = ((*urb).number_of_packets.max(0) as usize).min(MAX_ISO_PACKETS);
        std::slice::from_raw_parts_mut(urb.add(1).cast::<IsoPacketDesc>(), n)
    }
}

// ---------------------------------------------------------------------------------------------
// URB memory
// ---------------------------------------------------------------------------------------------

/// One isochronous URB and its buffer, at a fixed address.
///
/// The kernel keeps the URB's address from submit until it is reaped, and writes the status,
/// the packets' results and (for IN) the data back into it when it is reaped; usbfs copies OUT
/// data at submit. So the memory must neither move nor be freed while submitted. It is
/// allocated once, reached only through raw pointers, and freed only once reaped: an
/// `IsoUrb` dropped while still submitted (the device stopped answering, so it could not be
/// reaped in time) leaks its memory on purpose rather than let a later reap write into
/// freed memory.
pub struct IsoUrb {
    block: NonNull<UrbBlock>,
    buf: NonNull<u8>,
    cap: usize,
    /// Bytes reserved per packet: the endpoint's largest packet.
    packet_bytes: u32,
    submitted: bool,
}

// SAFETY: the memory is owned by this value alone (the kernel aside, see above).
unsafe impl Send for IsoUrb {}

impl IsoUrb {
    /// A URB for `endpoint` of up to `packets` packets of up to `packet_bytes` each.
    pub fn new(endpoint: u8, packets: usize, packet_bytes: u32) -> Self {
        assert!((1..=MAX_ISO_PACKETS).contains(&packets), "{packets} packets per URB");
        let cap = (packets * packet_bytes as usize).max(1);
        let buf = Box::into_raw(vec![0u8; cap].into_boxed_slice()).cast::<u8>();
        let urb = Urb {
            kind: URB_TYPE_ISO,
            endpoint,
            status: 0,
            flags: URB_ISO_ASAP,
            buffer: buf.cast(),
            buffer_length: 0,
            actual_length: 0,
            start_frame: 0,
            number_of_packets: 0,
            error_count: 0,
            signr: 0,
            usercontext: std::ptr::null_mut(),
        };
        let block = Box::into_raw(Box::new(UrbBlock { urb, iso: [IsoPacketDesc::default(); MAX_ISO_PACKETS] }));
        // SAFETY: Box::into_raw never returns null.
        unsafe {
            Self { block: NonNull::new_unchecked(block), buf: NonNull::new_unchecked(buf), cap, packet_bytes, submitted: false }
        }
    }

    /// The address the kernel knows this URB by.
    pub fn as_ptr(&self) -> *mut Urb {
        self.block.as_ptr().cast()
    }

    pub fn is_submitted(&self) -> bool {
        self.submitted
    }

    /// Record that the kernel has it (after a successful submit) or gave it back (reaped).
    pub fn set_submitted(&mut self, submitted: bool) {
        self.submitted = submitted;
    }

    fn block(&mut self) -> &mut UrbBlock {
        assert!(!self.submitted, "the kernel owns a submitted URB");
        // SAFETY: not submitted, so nothing but us touches it, and `&mut self` is exclusive.
        unsafe { self.block.as_mut() }
    }

    fn reset(&mut self, packets: usize) {
        let b = self.block();
        b.urb.status = 0;
        b.urb.actual_length = 0;
        b.urb.start_frame = 0;
        b.urb.error_count = 0;
        b.urb.number_of_packets = packets as i32;
    }

    /// Set up an OUT transfer of `packets` packets, `len()` bytes each (at most the packet
    /// size given to [`IsoUrb::new`]), and return their bytes, back to back, to fill.
    pub fn prepare_out(&mut self, packets: usize, mut len: impl FnMut() -> u32) -> &mut [u8] {
        assert!((1..=MAX_ISO_PACKETS).contains(&packets));
        self.reset(packets);
        let max = self.packet_bytes;
        let b = self.block();
        let mut total = 0usize;
        for d in &mut b.iso[..packets] {
            let n = len().min(max);
            *d = IsoPacketDesc { length: n, actual_length: 0, status: 0 };
            total += n as usize;
        }
        // The kernel sums the packets itself; this is what it would set.
        b.urb.buffer_length = total as i32;
        debug_assert!(total <= self.cap);
        // SAFETY: the buffer is `cap` bytes we own, not submitted (checked by `block`).
        unsafe { std::slice::from_raw_parts_mut(self.buf.as_ptr(), total.min(self.cap)) }
    }

    /// Set up an IN transfer of `packets` full-size packets.
    pub fn prepare_in(&mut self, packets: usize) {
        assert!((1..=MAX_ISO_PACKETS).contains(&packets));
        self.reset(packets);
        let size = self.packet_bytes;
        let b = self.block();
        for d in &mut b.iso[..packets] {
            *d = IsoPacketDesc { length: size, actual_length: 0, status: 0 };
        }
        b.urb.buffer_length = (size as usize * packets) as i32;
    }

    /// The URB's status after it was reaped: 0 or a negative errno.
    pub fn status(&mut self) -> i32 {
        self.block().urb.status
    }

    /// The packets' results after it was reaped.
    pub fn packets(&mut self) -> &[IsoPacketDesc] {
        let b = self.block();
        let n = (b.urb.number_of_packets.max(0) as usize).min(MAX_ISO_PACKETS);
        &b.iso[..n]
    }

    /// Packet `i`'s received bytes, for an IN transfer: usbfs lays IN packets out at their
    /// requested sizes, so packet `i` starts at `i` × the packet size.
    pub fn in_packet(&mut self, i: usize) -> &[u8] {
        let size = self.packet_bytes as usize;
        let Some(&d) = self.packets().get(i) else { return &[] };
        let len = (d.actual_length as usize).min(size);
        let start = i * size;
        if start + len > self.cap {
            return &[];
        }
        // SAFETY: within the buffer we own, not submitted (checked by `packets`).
        unsafe { std::slice::from_raw_parts(self.buf.as_ptr().add(start), len) }
    }
}

impl Drop for IsoUrb {
    fn drop(&mut self) {
        if self.submitted {
            // Never reaped: the kernel may still write into it. Leak it.
            return;
        }
        // SAFETY: allocated in `new` with these sizes, and given back by the kernel.
        unsafe {
            drop(Box::from_raw(self.block.as_ptr()));
            drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(self.buf.as_ptr(), self.cap)));
        }
    }
}

// ---------------------------------------------------------------------------------------------
// The transport on a real file descriptor
// ---------------------------------------------------------------------------------------------

#[cfg(any(target_os = "android", target_os = "linux"))]
mod sys {
    use std::ffi::c_void;
    use std::os::fd::{AsRawFd, OwnedFd};

    use super::*;
    use crate::usb_audio::requests::ControlRequest;
    use crate::usb_audio::stream::Transport;
    use crate::usb_audio::{UsbAudioError, UsbSpeed};

    /// A usbfs device node opened by someone with the right to (Android's `UsbManager`).
    #[derive(Debug)]
    pub struct Usbfs {
        fd: OwnedFd,
    }

    fn last_errno() -> i32 {
        std::io::Error::last_os_error().raw_os_error().unwrap_or(0)
    }

    impl Usbfs {
        /// Take over `fd`: it is closed when this is dropped.
        pub fn new(fd: OwnedFd) -> Self {
            Self { fd }
        }

        /// One ioctl, retried when a signal interrupts it. Ok holds its return value, Err the
        /// errno.
        fn ioctl<A>(&self, request: u32, arg: *mut A) -> Result<i32, i32> {
            loop {
                // SAFETY: every caller passes the structure (or null / an address) that
                // `request` names, valid for the call.
                let r = unsafe { libc::ioctl(self.fd.as_raw_fd(), request as libc::Ioctl, arg.cast::<c_void>()) };
                if r >= 0 {
                    return Ok(r);
                }
                let e = last_errno();
                if e != errno::EINTR {
                    return Err(e);
                }
            }
        }

        /// A request handed to the driver bound to `interface` (`USBDEVFS_IOCTL`).
        fn driver_ioctl(&self, interface: u8, code: u32) -> Result<i32, i32> {
            let mut c = Ioctl { ifno: i32::from(interface), ioctl_code: code as i32, data: std::ptr::null_mut() };
            self.ioctl(USBDEVFS_IOCTL, &mut c)
        }

        /// The raw descriptors: reading the device node from offset 0 gives the device
        /// descriptor and then every configuration, as `descriptors::parse` takes them (and as
        /// `UsbDeviceConnection.getRawDescriptors()` returns them). `pread`, so the offset of a
        /// file description shared with Java stays put.
        pub fn read_descriptors(&self) -> Result<Vec<u8>, UsbAudioError> {
            let mut out = Vec::new();
            let mut chunk = [0u8; 4096];
            while out.len() < 1 << 16 {
                // SAFETY: `chunk` is writable for its length.
                let n = unsafe {
                    libc::pread(self.fd.as_raw_fd(), chunk.as_mut_ptr().cast(), chunk.len(), out.len() as libc::off_t)
                };
                match n {
                    0 => break,
                    n if n > 0 => out.extend_from_slice(&chunk[..n as usize]),
                    _ => match last_errno() {
                        errno::EINTR => continue,
                        e => return Err(io_error("reading the descriptors", e)),
                    },
                }
            }
            Ok(out)
        }

        /// The bus speed, or None when the kernel can't tell (`USBDEVFS_GET_SPEED` arrived in
        /// Linux 4.14). SuperSpeed counts as high speed: its isochronous intervals are also
        /// 125 µs microframes, and USB Audio DACs stream at high-speed sizes on it.
        pub fn speed(&self) -> Result<Option<UsbSpeed>, UsbAudioError> {
            match self.ioctl(USBDEVFS_GET_SPEED, std::ptr::null_mut::<c_void>()) {
                Ok(SPEED_LOW | SPEED_FULL) => Ok(Some(UsbSpeed::Full)),
                Ok(SPEED_HIGH | SPEED_WIRELESS) => Ok(Some(UsbSpeed::High)),
                Ok(s @ (SPEED_SUPER | SPEED_SUPER_PLUS)) => {
                    log::warn!("USB audio: SuperSpeed device (speed {s}), paced as high speed");
                    Ok(Some(UsbSpeed::High))
                }
                Ok(_) => Ok(None),
                Err(e) if is_gone(e) => Err(UsbAudioError::DeviceGone),
                Err(_) => Ok(None),
            }
        }
    }

    impl Transport for Usbfs {
        fn control(&self, req: &ControlRequest, data: &mut [u8], timeout_ms: u32) -> Result<usize, UsbAudioError> {
            let mut out = [0u8; 4];
            let out_bytes = req.out_bytes();
            out[..out_bytes.len()].copy_from_slice(out_bytes);
            let length = req.length();
            let ptr: *mut c_void = if out_bytes.is_empty() {
                assert!(data.len() >= usize::from(length), "answer buffer shorter than wLength");
                data.as_mut_ptr().cast()
            } else {
                out.as_mut_ptr().cast()
            };
            let mut c = CtrlTransfer {
                request_type: req.request_type,
                request: req.request,
                value: req.value,
                index: req.index,
                length,
                timeout: timeout_ms,
                data: if length == 0 { std::ptr::null_mut() } else { ptr },
            };
            self.ioctl(USBDEVFS_CONTROL, &mut c).map(|n| n as usize).map_err(|e| io_error("control transfer", e))
        }

        /// `USBDEVFS_DISCONNECT_CLAIM` unbinds the kernel's driver (snd-usb-audio) and claims
        /// the interface in one step, so nothing can bind in between. EXCEPT_DRIVER "usbfs"
        /// leaves another program's claim alone, and the CLAIMINTERFACE after it then says
        /// EBUSY for that case (and nothing for an interface we already hold). Kernels before
        /// 3.15 lack it (ENOTTY), and an SELinux policy could deny it (EACCES / EPERM): then
        /// unbind with `USBDEVFS_DISCONNECT` and claim, which is what Android's own
        /// `UsbDeviceConnection.claimInterface(…, force = true)` does.
        fn claim_interface(&self, interface: u8) -> Result<(), UsbAudioError> {
            let claim_err = |e: i32| match e {
                errno::EBUSY => UsbAudioError::Busy { interface },
                e => io_error("claiming an interface", e),
            };
            let mut dc = DisconnectClaim { interface: u32::from(interface), flags: DISCONNECT_CLAIM_EXCEPT_DRIVER, driver: [0; 256] };
            dc.driver[..5].copy_from_slice(b"usbfs");
            match self.ioctl(USBDEVFS_DISCONNECT_CLAIM, &mut dc) {
                Ok(_) => {}
                Err(errno::ENOTTY | errno::EACCES | errno::EPERM) => match self.driver_ioctl(interface, USBDEVFS_DISCONNECT) {
                    // ENODATA: no driver was bound.
                    Ok(_) | Err(errno::ENODATA) => {}
                    Err(e) => return Err(claim_err(e)),
                },
                Err(e) => return Err(claim_err(e)),
            }
            let mut n = u32::from(interface);
            self.ioctl(USBDEVFS_CLAIMINTERFACE, &mut n).map(|_| ()).map_err(claim_err)
        }

        fn release_interface(&self, interface: u8) -> Result<(), UsbAudioError> {
            let mut n = u32::from(interface);
            self.ioctl(USBDEVFS_RELEASEINTERFACE, &mut n).map(|_| ()).map_err(|e| io_error("releasing an interface", e))
        }

        fn attach_kernel_driver(&self, interface: u8) -> Result<(), UsbAudioError> {
            self.driver_ioctl(interface, USBDEVFS_CONNECT).map(|_| ()).map_err(|e| io_error("reattaching the kernel driver", e))
        }

        /// `USBDEVFS_GETDRIVER`. usbfs answers ENODATA both for an interface without a driver
        /// and for one that doesn't exist; a program's claim reads as "usbfs".
        fn kernel_driver(&self, interface: u8) -> Result<Option<String>, UsbAudioError> {
            let mut g = GetDriver { interface: u32::from(interface), driver: [0; 256] };
            match self.ioctl(USBDEVFS_GETDRIVER, &mut g) {
                Ok(_) => {
                    let end = g.driver.iter().position(|&b| b == 0).unwrap_or(g.driver.len());
                    Ok(Some(String::from_utf8_lossy(&g.driver[..end]).into_owned()))
                }
                Err(errno::ENODATA) => Ok(None),
                Err(e) => Err(io_error("asking for an interface's driver", e)),
            }
        }

        fn set_interface(&self, interface: u8, alt_setting: u8) -> Result<(), UsbAudioError> {
            let mut s = SetInterface { interface: u32::from(interface), alt_setting: u32::from(alt_setting) };
            self.ioctl(USBDEVFS_SETINTERFACE, &mut s).map(|_| ()).map_err(|e| io_error("selecting an alt setting", e))
        }

        fn clear_halt(&self, endpoint: u8) -> Result<(), UsbAudioError> {
            let mut n = u32::from(endpoint);
            self.ioctl(USBDEVFS_CLEAR_HALT, &mut n).map(|_| ()).map_err(|e| io_error("clearing a halt", e))
        }

        fn reset_device(&self) -> Result<(), UsbAudioError> {
            self.ioctl(USBDEVFS_RESET, std::ptr::null_mut::<c_void>()).map(|_| ()).map_err(|e| io_error("resetting the device", e))
        }

        unsafe fn submit_urb(&self, urb: *mut Urb) -> Result<(), UsbAudioError> {
            self.ioctl(USBDEVFS_SUBMITURB, urb).map(|_| ()).map_err(|e| io_error("submitting a transfer", e))
        }

        fn discard_urb(&self, urb: *mut Urb) {
            // EINVAL: it already completed. The kernel only compares the address.
            let _ = self.ioctl(USBDEVFS_DISCARDURB, urb);
        }

        /// `USBDEVFS_REAPURBNDELAY`, waiting with poll(): usbfs signals a reapable URB with
        /// POLLOUT, and a disconnected device with POLLHUP / POLLERR. Completed URBs stay
        /// reapable after a disconnect; ENODEV comes once none is left.
        fn reap_urb(&self, timeout_ms: u32) -> Result<Option<*mut Urb>, UsbAudioError> {
            let mut waited = false;
            loop {
                let mut p: *mut Urb = std::ptr::null_mut();
                match self.ioctl(USBDEVFS_REAPURBNDELAY, &mut p) {
                    Ok(_) => return Ok(Some(p)),
                    Err(errno::EAGAIN) if !waited => {}
                    Err(errno::EAGAIN) => return Ok(None),
                    Err(e) => return Err(io_error("reaping a transfer", e)),
                }
                let mut pfd = libc::pollfd { fd: self.fd.as_raw_fd(), events: libc::POLLOUT, revents: 0 };
                // SAFETY: one valid pollfd.
                let r = unsafe { libc::poll(&mut pfd, 1, timeout_ms.min(i32::MAX as u32) as libc::c_int) };
                if r < 0 {
                    match last_errno() {
                        errno::EINTR => continue,
                        e => return Err(io_error("waiting for a transfer", e)),
                    }
                }
                if r == 0 {
                    return Ok(None);
                }
                if pfd.revents & libc::POLLOUT == 0 && pfd.revents & (libc::POLLHUP | libc::POLLERR) != 0 {
                    return Err(UsbAudioError::DeviceGone);
                }
                waited = true;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::mem::offset_of;

    /// Stand-ins for a pointer of each ABI: 4 bytes aligned to 4 (armeabi-v7a, x86), 8 bytes
    /// aligned to 8 (arm64-v8a, x86_64).
    #[repr(C, align(4))]
    struct Ptr32([u8; 4]);
    #[repr(C, align(8))]
    struct Ptr64([u8; 8]);

    /// Sizes and offsets from usbdevice_fs.h, worked out by hand for each ABI (and checked
    /// with the NDK's clang against the header itself for all four Android ABIs).
    #[test]
    fn layouts_on_both_pointer_widths() {
        assert_eq!(size_of::<UrbOf<Ptr64>>(), 56);
        assert_eq!(size_of::<UrbOf<Ptr32>>(), 44);
        assert_eq!(
            (offset_of!(UrbOf<Ptr64>, status), offset_of!(UrbOf<Ptr64>, buffer), offset_of!(UrbOf<Ptr64>, number_of_packets)),
            (4, 16, 36)
        );
        assert_eq!((offset_of!(UrbOf<Ptr64>, signr), offset_of!(UrbOf<Ptr64>, usercontext)), (44, 48));
        assert_eq!(
            (offset_of!(UrbOf<Ptr32>, buffer), offset_of!(UrbOf<Ptr32>, number_of_packets), offset_of!(UrbOf<Ptr32>, usercontext)),
            (12, 28, 40)
        );
        assert_eq!(size_of::<IsoPacketDesc>(), 12);
        assert_eq!(size_of::<CtrlTransferOf<Ptr64>>(), 24);
        assert_eq!(size_of::<CtrlTransferOf<Ptr32>>(), 16);
        assert_eq!((offset_of!(CtrlTransferOf<Ptr64>, timeout), offset_of!(CtrlTransferOf<Ptr64>, data)), (8, 16));
        assert_eq!(offset_of!(CtrlTransferOf<Ptr32>, data), 12);
        assert_eq!(size_of::<IoctlOf<Ptr64>>(), 16);
        assert_eq!(size_of::<IoctlOf<Ptr32>>(), 12);
        assert_eq!(size_of::<SetInterface>(), 8);
        assert_eq!(size_of::<DisconnectClaim>(), 264);
        assert_eq!(size_of::<GetDriver>(), 260);
        // The host's own pointers give one of the two.
        assert_eq!(size_of::<Urb>(), if cfg!(target_pointer_width = "64") { 56 } else { 44 });
    }

    /// The well-known values (strace, libusb), derived here from the _IOC formula.
    #[test]
    fn ioctl_numbers() {
        assert_eq!(control_code::<Ptr64>(), 0xC018_5500);
        assert_eq!(control_code::<Ptr32>(), 0xC010_5500);
        assert_eq!(submiturb_code::<Ptr64>(), 0x8038_550A);
        assert_eq!(submiturb_code::<Ptr32>(), 0x802C_550A);
        assert_eq!(reapurb_code::<Ptr64>(), 0x4008_550C);
        assert_eq!(reapurb_code::<Ptr32>(), 0x4004_550C);
        assert_eq!(reapurbndelay_code::<Ptr64>(), 0x4008_550D);
        assert_eq!(reapurbndelay_code::<Ptr32>(), 0x4004_550D);
        assert_eq!(ioctl_code::<Ptr64>(), 0xC010_5512);
        assert_eq!(ioctl_code::<Ptr32>(), 0xC00C_5512);
        // Pointer-free ones are the same on both.
        assert_eq!(USBDEVFS_SETINTERFACE, 0x8008_5504);
        assert_eq!(USBDEVFS_GETDRIVER, 0x4104_5508);
        assert_eq!(USBDEVFS_DISCARDURB, 0x550B);
        assert_eq!(USBDEVFS_CLAIMINTERFACE, 0x8004_550F);
        assert_eq!(USBDEVFS_RELEASEINTERFACE, 0x8004_5510);
        assert_eq!(USBDEVFS_RESET, 0x5514);
        assert_eq!(USBDEVFS_CLEAR_HALT, 0x8004_5515);
        assert_eq!(USBDEVFS_DISCONNECT, 0x5516);
        assert_eq!(USBDEVFS_CONNECT, 0x5517);
        assert_eq!(USBDEVFS_DISCONNECT_CLAIM, 0x8108_551B);
        assert_eq!(USBDEVFS_GET_SPEED, 0x551F);
        assert_eq!(USBDEVFS_CONTROL, if cfg!(target_pointer_width = "64") { 0xC018_5500 } else { 0xC010_5500 });
    }

    #[test]
    fn urb_memory() {
        let mut u = IsoUrb::new(0x01, 16, 776);
        let lens = [6u32 * 8, 5 * 8, 2000];
        let mut i = 0;
        let data = u.prepare_out(3, || {
            i += 1;
            lens[i - 1]
        });
        // The third packet is clamped to the packet size.
        assert_eq!(data.len(), 48 + 40 + 776);
        data.fill(0xAA);
        let p = u.as_ptr();
        // SAFETY: not submitted; read only.
        unsafe {
            assert_eq!(((*p).kind, (*p).endpoint, (*p).flags, (*p).number_of_packets), (URB_TYPE_ISO, 0x01, URB_ISO_ASAP, 3));
            assert_eq!((*p).buffer_length, 864);
            let d = iso_descs(p);
            assert_eq!(d.iter().map(|d| d.length).collect::<Vec<_>>(), [48, 40, 776]);
            // The descriptors sit right after the header, as the kernel reads them.
            assert_eq!(d.as_ptr() as usize - p as usize, size_of::<Urb>());
        }

        let mut f = IsoUrb::new(0x81, 2, 4);
        f.prepare_in(2);
        // SAFETY: as above, then written as the kernel would on reap.
        unsafe {
            let d = iso_descs(f.as_ptr());
            assert_eq!(d.len(), 2);
            d[1].actual_length = 3;
            std::ptr::copy_nonoverlapping([1u8, 2, 3].as_ptr(), (*f.as_ptr()).buffer.cast::<u8>().add(4), 3);
        }
        assert_eq!(f.in_packet(1), [1, 2, 3]);
        assert_eq!(f.in_packet(0), [] as [u8; 0]);
        assert_eq!(f.in_packet(5), [] as [u8; 0]);

        // Dropped while "submitted": leaked, not freed (nothing to observe but no crash).
        let mut leaked = IsoUrb::new(0x01, 1, 8);
        leaked.set_submitted(true);
        drop(leaked);
    }
}
