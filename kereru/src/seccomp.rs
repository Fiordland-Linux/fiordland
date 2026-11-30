#[cfg(target_arch = "x86_64")]
use std::io::{Seek, Write};

#[cfg(target_arch = "x86_64")]
const AUDIT_ARCH_X86_64: u32 = 0xC000_003E;
#[cfg(target_arch = "x86_64")]
const X32_BIT: u32 = 0x4000_0000;
#[cfg(target_arch = "x86_64")]
const BPF_LD_W_ABS: u16 = 0x20;
#[cfg(target_arch = "x86_64")]
const BPF_JEQ_K: u16 = 0x15;
#[cfg(target_arch = "x86_64")]
const BPF_JSET_K: u16 = 0x45;
#[cfg(target_arch = "x86_64")]
const BPF_RET_K: u16 = 0x06;
#[cfg(target_arch = "x86_64")]
const RET_ALLOW: u32 = 0x7fff_0000;
#[cfg(target_arch = "x86_64")]
const RET_KILL: u32 = 0x8000_0000;
#[cfg(target_arch = "x86_64")]
const RET_EPERM: u32 = 0x0005_0000 | libc::EPERM as u32;

#[cfg(target_arch = "x86_64")]
pub const DENIED: &[libc::c_long] = &[
    libc::SYS_ptrace,
    libc::SYS_process_vm_readv,
    libc::SYS_process_vm_writev,
    libc::SYS_kcmp,
    libc::SYS_pidfd_getfd,
    libc::SYS_kexec_load,
    libc::SYS_kexec_file_load,
    libc::SYS_init_module,
    libc::SYS_finit_module,
    libc::SYS_delete_module,
    libc::SYS_bpf,
    libc::SYS_perf_event_open,
    libc::SYS_keyctl,
    libc::SYS_add_key,
    libc::SYS_request_key,
    libc::SYS_userfaultfd,
    libc::SYS_mount,
    libc::SYS_umount2,
    libc::SYS_pivot_root,
    libc::SYS_chroot,
    libc::SYS_open_tree,
    libc::SYS_move_mount,
    libc::SYS_fsopen,
    libc::SYS_fsconfig,
    libc::SYS_fsmount,
    libc::SYS_fspick,
    libc::SYS_mount_setattr,
    libc::SYS_setns,
    libc::SYS_reboot,
    libc::SYS_swapon,
    libc::SYS_swapoff,
    libc::SYS_acct,
    libc::SYS_syslog,
    libc::SYS_quotactl,
    libc::SYS_iopl,
    libc::SYS_ioperm,
    libc::SYS_open_by_handle_at,
    libc::SYS_name_to_handle_at,
    libc::SYS_fanotify_init,
    libc::SYS_lookup_dcookie,
    libc::SYS_io_uring_setup,
    libc::SYS_io_uring_enter,
    libc::SYS_io_uring_register,
    libc::SYS_settimeofday,
    libc::SYS_clock_settime,
    libc::SYS_clock_adjtime,
    libc::SYS_adjtimex,
    libc::SYS_sethostname,
    libc::SYS_setdomainname,
];

#[cfg(target_arch = "x86_64")]
fn insn(code: u16, jt: u8, jf: u8, k: u32) -> [u8; 8] {
    let mut b = [0u8; 8];
    b[0..2].copy_from_slice(&code.to_ne_bytes());
    b[2] = jt;
    b[3] = jf;
    b[4..8].copy_from_slice(&k.to_ne_bytes());
    b
}

#[cfg(target_arch = "x86_64")]
pub fn program(denied: &[libc::c_long]) -> Vec<u8> {
    let n = denied.len();
    let kill = n + 6;
    let mut p: Vec<[u8; 8]> = Vec::with_capacity(n + 8);
    p.push(insn(BPF_LD_W_ABS, 0, 0, 4));
    p.push(insn(BPF_JEQ_K, 0, (kill - 2) as u8, AUDIT_ARCH_X86_64));
    p.push(insn(BPF_LD_W_ABS, 0, 0, 0));
    p.push(insn(BPF_JSET_K, (kill - 4) as u8, 0, X32_BIT));
    for (i, nr) in denied.iter().enumerate() {
        let to_eperm = (n - i) as u8;
        p.push(insn(BPF_JEQ_K, to_eperm, 0, *nr as u32));
    }
    p.push(insn(BPF_RET_K, 0, 0, RET_ALLOW));
    p.push(insn(BPF_RET_K, 0, 0, RET_EPERM));
    p.push(insn(BPF_RET_K, 0, 0, RET_KILL));
    p.concat()
}

#[cfg(target_arch = "x86_64")]
pub fn filter_file() -> Option<std::fs::File> {
    use std::os::fd::FromRawFd;
    let fd = unsafe { libc::memfd_create(c"kereru-seccomp".as_ptr(), 0) };
    if fd < 0 {
        return None;
    }
    let mut f = unsafe { std::fs::File::from_raw_fd(fd) };
    f.write_all(&program(DENIED)).ok()?;
    f.rewind().ok()?;
    Some(f)
}

#[cfg(not(target_arch = "x86_64"))]
pub fn filter_file() -> Option<std::fs::File> {
    None
}

#[cfg(all(test, target_arch = "x86_64"))]
mod tests {
    use super::*;

    struct Insn {
        code: u16,
        jt: u8,
        jf: u8,
        k: u32,
    }

    fn decode(raw: &[u8]) -> Vec<Insn> {
        raw.chunks(8)
            .map(|c| Insn {
                code: u16::from_ne_bytes([c[0], c[1]]),
                jt: c[2],
                jf: c[3],
                k: u32::from_ne_bytes([c[4], c[5], c[6], c[7]]),
            })
            .collect()
    }

    fn run(prog: &[Insn], arch: u32, nr: u32) -> u32 {
        let mut acc = 0u32;
        let mut pc = 0usize;
        loop {
            let i = &prog[pc];
            pc += 1;
            match i.code {
                BPF_LD_W_ABS => acc = if i.k == 4 { arch } else { nr },
                BPF_JEQ_K => pc += if acc == i.k { i.jt } else { i.jf } as usize,
                BPF_JSET_K => pc += if acc & i.k != 0 { i.jt } else { i.jf } as usize,
                BPF_RET_K => return i.k,
                other => panic!("unexpected opcode {other:#x}"),
            }
        }
    }

    #[test]
    fn program_is_well_formed() {
        let raw = program(DENIED);
        assert_eq!(raw.len() % 8, 0);
        assert_eq!(raw.len() / 8, DENIED.len() + 7);
        let prog = decode(&raw);
        for (idx, i) in prog.iter().enumerate() {
            if i.code == BPF_JEQ_K || i.code == BPF_JSET_K {
                assert!(idx + 1 + (i.jt.max(i.jf) as usize) < prog.len());
            }
        }
    }

    #[test]
    fn denies_dangerous_calls_and_allows_normal_ones() {
        let prog = decode(&program(DENIED));
        for nr in DENIED {
            assert_eq!(run(&prog, AUDIT_ARCH_X86_64, *nr as u32), RET_EPERM, "{nr}");
        }
        for nr in [
            libc::SYS_read,
            libc::SYS_write,
            libc::SYS_openat,
            libc::SYS_mmap,
            libc::SYS_futex,
            libc::SYS_clone3,
            libc::SYS_ioctl,
            libc::SYS_socket,
            libc::SYS_memfd_create,
            libc::SYS_exit_group,
        ] {
            assert_eq!(run(&prog, AUDIT_ARCH_X86_64, nr as u32), RET_ALLOW, "{nr}");
        }
    }

    #[test]
    fn rejects_other_abis() {
        let prog = decode(&program(DENIED));
        assert_eq!(run(&prog, 0x4000_0003, 1), RET_KILL);
        assert_eq!(
            run(&prog, AUDIT_ARCH_X86_64, X32_BIT | libc::SYS_read as u32),
            RET_KILL
        );
    }

    #[test]
    fn filter_file_holds_the_program() {
        use std::io::Read;
        let mut f = filter_file().unwrap();
        let mut got = Vec::new();
        f.read_to_end(&mut got).unwrap();
        assert_eq!(got, program(DENIED));
    }
}
