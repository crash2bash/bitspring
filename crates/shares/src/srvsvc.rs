//! The share list (srvsvc NetrShareEnum, level 1) in classic NDR, the transfer syntax every
//! server speaks. smb-rs's own call offers only NDR64, which Samba refuses — and Samba is what
//! nearly every NAS runs.
//!
//! One DCE/RPC bind and one request over the `srvsvc` pipe, each a single transceive (MS-RPCE,
//! MS-SRVS 3.1.4.8). Only what this needs: little-endian, no authentication, an answer in one
//! fragment (a few hundred shares fit).

use anyhow::{Result, anyhow, bail, ensure};
use smb::{Client, IoctlBuffer, PipeTransceiveRequest};

/// SRVSVC 4b324fc8-1670-01d3-1278-5a47bf6ee188, version 3.0.
const SRVSVC: [u8; 16] = uuid(0x4b32_4fc8, 0x1670, 0x01d3, [0x12, 0x78, 0x5a, 0x47, 0xbf, 0x6e, 0xe1, 0x88]);
/// NDR 8a885d04-1ceb-11c9-9fe8-08002b104860, version 2.
const NDR: [u8; 16] = uuid(0x8a88_5d04, 0x1ceb, 0x11c9, [0x9f, 0xe8, 0x08, 0x00, 0x2b, 0x10, 0x48, 0x60]);
const OP_NETR_SHARE_ENUM: u16 = 15;
const MAX_FRAG: u16 = 4280;
const MAX_ANSWER: u32 = 64 << 10;

const fn uuid(a: u32, b: u16, c: u16, d: [u8; 8]) -> [u8; 16] {
    let a = a.to_le_bytes();
    let b = b.to_le_bytes();
    let c = c.to_le_bytes();
    [a[0], a[1], a[2], a[3], b[0], b[1], c[0], c[1], d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7]]
}

/// A share as the server lists it: its name and type (0 = disk; the high bit = hidden/special).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ShareInfo {
    pub name: String,
    pub kind: u32,
}

impl ShareInfo {
    pub fn is_disk(&self) -> bool {
        self.kind & 0xffff == 0
    }
}

/// The shares of `server`, over an IPC$ session already set up on `client`.
pub fn list(client: &Client, server: &str) -> Result<Vec<ShareInfo>> {
    let pipe = client.open_pipe(server, "srvsvc").map_err(anyhow::Error::from)?;
    let call = |pdu: Vec<u8>| -> Result<Vec<u8>> {
        let out = pipe.fsctl_with_options(PipeTransceiveRequest::from(IoctlBuffer::from(pdu)), MAX_ANSWER).map_err(anyhow::Error::from)?;
        let bytes: &[u8] = &out;
        Ok(bytes.to_vec())
    };
    let ack = call(bind_pdu(2))?;
    check_bind_ack(&ack)?;
    let answer = call(request_pdu(3, OP_NETR_SHARE_ENUM, &share_enum_stub(server)))?;
    let _ = pipe.close();
    parse_share_enum(response_stub(&answer)?)
}

fn header(ptype: u8, call_id: u32, body_len: usize) -> Vec<u8> {
    let mut h = vec![5, 0, ptype, 0x03, 0x10, 0, 0, 0];
    h.extend_from_slice(&((16 + body_len) as u16).to_le_bytes());
    h.extend_from_slice(&0u16.to_le_bytes());
    h.extend_from_slice(&call_id.to_le_bytes());
    h
}

fn bind_pdu(call_id: u32) -> Vec<u8> {
    let mut b = Vec::new();
    b.extend_from_slice(&MAX_FRAG.to_le_bytes());
    b.extend_from_slice(&MAX_FRAG.to_le_bytes());
    b.extend_from_slice(&0u32.to_le_bytes()); // assoc group
    b.extend_from_slice(&[1, 0, 0, 0]); // one context
    b.extend_from_slice(&0u16.to_le_bytes()); // context id
    b.extend_from_slice(&[1, 0]); // one transfer syntax
    b.extend_from_slice(&SRVSVC);
    b.extend_from_slice(&3u16.to_le_bytes());
    b.extend_from_slice(&0u16.to_le_bytes());
    b.extend_from_slice(&NDR);
    b.extend_from_slice(&2u32.to_le_bytes());
    let mut pdu = header(11, call_id, b.len());
    pdu.extend(b);
    pdu
}

fn common(pdu: &[u8], ptype: u8) -> Result<&[u8]> {
    ensure!(pdu.len() >= 16 && pdu[0] == 5, "not a DCE/RPC answer");
    if pdu[2] == 3 {
        let status = pdu.get(24..28).map_or(0, |s| u32::from_le_bytes(s.try_into().unwrap()));
        bail!("the server refused the share list (RPC fault {status:#x})");
    }
    ensure!(pdu[2] == ptype, "unexpected DCE/RPC answer type {}", pdu[2]);
    ensure!(pdu[4] & 0xf0 == 0x10, "the server answered big-endian");
    ensure!(pdu[3] & 0x03 == 0x03, "the share list came in several fragments");
    let len = u16::from_le_bytes([pdu[8], pdu[9]]) as usize;
    let auth = u16::from_le_bytes([pdu[10], pdu[11]]) as usize;
    ensure!(len <= pdu.len() && len >= 16 + auth, "short DCE/RPC answer");
    Ok(&pdu[16..len - auth])
}

fn check_bind_ack(pdu: &[u8]) -> Result<()> {
    let body = common(pdu, 12)?;
    let mut r = Reader { b: body, at: 8 };
    let addr_len = r.u16()? as usize;
    r.at += addr_len;
    r.align(4);
    let results = r.u8()?;
    r.at += 3;
    ensure!(results >= 1, "the server accepted no context");
    let result = r.u16()?;
    ensure!(result == 0, "the server refused classic NDR (result {result})");
    Ok(())
}

fn request_pdu(call_id: u32, opnum: u16, stub: &[u8]) -> Vec<u8> {
    let mut b = Vec::new();
    b.extend_from_slice(&(stub.len() as u32).to_le_bytes()); // alloc hint
    b.extend_from_slice(&0u16.to_le_bytes()); // context id
    b.extend_from_slice(&opnum.to_le_bytes());
    b.extend_from_slice(stub);
    let mut pdu = header(0, call_id, b.len());
    pdu.extend(b);
    pdu
}

fn response_stub(pdu: &[u8]) -> Result<&[u8]> {
    let body = common(pdu, 2)?;
    ensure!(body.len() >= 8, "short RPC response");
    Ok(&body[8..])
}

/// NetrShareEnum(ServerName, InfoStruct{Level 1, empty container}, MAXDWORD, ResumeHandle 0).
fn share_enum_stub(server: &str) -> Vec<u8> {
    let mut s = Vec::new();
    let name: Vec<u16> = format!("\\\\{server}").encode_utf16().chain([0]).collect();
    s.extend_from_slice(&0x0002_0000u32.to_le_bytes()); // unique pointer
    let n = name.len() as u32;
    s.extend_from_slice(&n.to_le_bytes());
    s.extend_from_slice(&0u32.to_le_bytes());
    s.extend_from_slice(&n.to_le_bytes());
    for c in name {
        s.extend_from_slice(&c.to_le_bytes());
    }
    while !s.len().is_multiple_of(4) {
        s.push(0);
    }
    s.extend_from_slice(&1u32.to_le_bytes()); // Level
    s.extend_from_slice(&1u32.to_le_bytes()); // union arm
    s.extend_from_slice(&0x0002_0004u32.to_le_bytes()); // -> SHARE_INFO_1_CONTAINER
    s.extend_from_slice(&0u32.to_le_bytes()); // EntriesRead
    s.extend_from_slice(&0u32.to_le_bytes()); // Buffer: null
    s.extend_from_slice(&u32::MAX.to_le_bytes()); // PreferedMaximumLength
    s.extend_from_slice(&0x0002_0008u32.to_le_bytes()); // -> ResumeHandle
    s.extend_from_slice(&0u32.to_le_bytes());
    s
}

struct Reader<'a> {
    b: &'a [u8],
    at: usize,
}

impl Reader<'_> {
    fn take(&mut self, n: usize) -> Result<&[u8]> {
        let s = self.b.get(self.at..self.at + n).ok_or_else(|| anyhow!("the share list is cut short"))?;
        self.at += n;
        Ok(s)
    }
    fn u8(&mut self) -> Result<u8> {
        Ok(self.take(1)?[0])
    }
    fn u16(&mut self) -> Result<u16> {
        Ok(u16::from_le_bytes(self.take(2)?.try_into().unwrap()))
    }
    fn u32(&mut self) -> Result<u32> {
        Ok(u32::from_le_bytes(self.take(4)?.try_into().unwrap()))
    }
    fn align(&mut self, n: usize) {
        self.at = self.at.div_ceil(n) * n;
    }
    /// A conformant varying UTF-16 string (the pointee of a non-null pointer).
    fn string(&mut self) -> Result<String> {
        self.align(4);
        let _max = self.u32()?;
        let _offset = self.u32()?;
        let count = self.u32()? as usize;
        ensure!(count <= 4096, "a share name too long");
        let raw = self.take(count * 2)?;
        let units: Vec<u16> = raw.chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect();
        Ok(String::from_utf16_lossy(&units).trim_end_matches('\0').to_string())
    }
}

fn parse_share_enum(stub: &[u8]) -> Result<Vec<ShareInfo>> {
    let mut r = Reader { b: stub, at: 0 };
    let level = r.u32()?;
    let _arm = r.u32()?;
    ensure!(level == 1, "the server answered level {level}");
    // No container, or no array in it: no shares here, but the status at the end still says
    // whether that is the list or a refusal to give one.
    let mut out = Vec::new();
    if r.u32()? != 0 {
        let count = r.u32()? as usize;
        if r.u32()? != 0 {
            let max = r.u32()? as usize;
            ensure!(count <= max && count <= 10_000, "a share list of {count}");
            let mut fixed = Vec::with_capacity(count);
            for _ in 0..count {
                let name_ptr = r.u32()?;
                let kind = r.u32()?;
                let remark_ptr = r.u32()?;
                fixed.push((name_ptr, kind, remark_ptr));
            }
            out.reserve(count);
            for (name_ptr, kind, remark_ptr) in fixed {
                let name = if name_ptr != 0 { r.string()? } else { String::new() };
                if remark_ptr != 0 {
                    r.string()?;
                }
                out.push(ShareInfo { name, kind });
            }
        }
    }
    // TotalEntries, ResumeHandle, then the status.
    let _total = r.u32()?;
    if r.u32()? != 0 {
        r.u32()?;
    }
    let status = r.u32()?;
    // ERROR_ACCESS_DENIED: let in, but not to see the list. For the listener, a sign-in refused.
    if status == 5 {
        return Err(anyhow::Error::new(crate::Refusal::Login).context("the server won't show this account its shares"));
    }
    ensure!(status == 0, "the server refused the share list (error {status:#x})");
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn put_string(s: &mut Vec<u8>, text: &str) {
        while !s.len().is_multiple_of(4) {
            s.push(0);
        }
        let units: Vec<u16> = text.encode_utf16().chain([0]).collect();
        for v in [units.len() as u32, 0, units.len() as u32] {
            s.extend_from_slice(&v.to_le_bytes());
        }
        for u in units {
            s.extend_from_slice(&u.to_le_bytes());
        }
    }

    /// An answer with no container (or an empty array) and then `status`.
    fn empty_answer(container: bool, status: u32) -> Vec<u8> {
        let mut s = Vec::new();
        let head: &[u32] = if container { &[1, 1, 0x20000, 0, 0] } else { &[1, 1, 0] };
        for v in head.iter().chain(&[0u32, 0, status]) {
            s.extend_from_slice(&v.to_le_bytes());
        }
        s
    }

    #[test]
    fn an_empty_list_still_says_whether_it_was_refused() {
        assert_eq!(parse_share_enum(&empty_answer(false, 0)).unwrap().len(), 0);
        assert_eq!(parse_share_enum(&empty_answer(true, 0)).unwrap().len(), 0);
        for container in [false, true] {
            let e = parse_share_enum(&empty_answer(container, 5)).unwrap_err();
            assert_eq!(crate::refusal(&e), Some(crate::Refusal::Login), "{e:#}");
        }
        assert!(parse_share_enum(&empty_answer(true, 0x32)).is_err());
    }

    #[test]
    fn a_share_list_reads_with_remarks_and_padding() {
        let mut s = Vec::new();
        for v in [1u32, 1, 0x20000, 3, 0x20004, 3] {
            s.extend_from_slice(&v.to_le_bytes());
        }
        let shares = [("music", 0u32, "Mü"), ("IPC$", 0x8000_0003, "IPC Service"), ("Photos", 0, "")];
        for (i, (_, kind, _)) in shares.iter().enumerate() {
            for v in [0x20008 + i as u32 * 8, *kind, 0x2000c + i as u32 * 8] {
                s.extend_from_slice(&v.to_le_bytes());
            }
        }
        for (name, _, remark) in shares {
            put_string(&mut s, name);
            put_string(&mut s, remark);
        }
        while !s.len().is_multiple_of(4) {
            s.push(0);
        }
        for v in [3u32, 0x20020, 0, 0] {
            s.extend_from_slice(&v.to_le_bytes());
        }
        let got = parse_share_enum(&s).unwrap();
        assert_eq!(got.iter().map(|s| s.name.as_str()).collect::<Vec<_>>(), ["music", "IPC$", "Photos"]);
        assert!(got[0].is_disk() && !got[1].is_disk() && got[2].is_disk());
    }

    #[test]
    fn the_request_names_the_server_and_level_one() {
        let s = share_enum_stub("nas");
        // "\\nas" + NUL = 6 UTF-16 units.
        assert_eq!(&s[4..8], &6u32.to_le_bytes());
        assert_eq!(s.len() % 4, 0);
        let pdu = request_pdu(3, OP_NETR_SHARE_ENUM, &s);
        assert_eq!(u16::from_le_bytes([pdu[8], pdu[9]]) as usize, pdu.len());
        assert_eq!(&pdu[22..24], &15u16.to_le_bytes());
        let bind = bind_pdu(2);
        assert_eq!(bind.len(), 72);
        assert_eq!(&bind[32..48], &SRVSVC);
    }
}
