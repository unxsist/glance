import Foundation

// Windows: SerialPortWindows.swift.
#if !os(Windows)
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The handful of OS-specific serial calls, kept in one place so `SerialPort`
/// itself reads as plain POSIX.
///
/// Several of these request codes are function-like C macros (`_IOW(...)`)
/// that Swift does not import, so they are spelled out as numbers. They were
/// taken from the system headers named next to each one.
enum SerialPlatform {
    #if canImport(Darwin)
    // <sys/ttycom.h>
    static let TIOCEXCL: UInt = 0x2000_740D        // _IO('t', 13)
    static let TIOCNXCL: UInt = 0x2000_740E        // _IO('t', 14)
    static let TIOCMGET: UInt = 0x4004_746A        // _IOR('t', 106, int)
    static let TIOCMSET: UInt = 0x8004_746D        // _IOW('t', 109, int)
    // <IOKit/serial/ioss.h>
    static let IOSSIOSPEED: UInt = 0x8008_5402     // _IOW('T', 2, speed_t), speed_t is 64-bit
    static let IOSSDATALAT: UInt = 0x8008_5400     // _IOW('T', 0, unsigned long)
    #else
    // <asm-generic/ioctls.h>
    static let TIOCEXCL: UInt = 0x540C
    static let TIOCNXCL: UInt = 0x540D
    static let TIOCMGET: UInt = 0x5415
    static let TIOCMSET: UInt = 0x5418
    static let TCGETS2: UInt = 0x802C_542A         // _IOR('T', 0x2A, struct termios2)
    static let TCSETS2: UInt = 0x402C_542B         // _IOW('T', 0x2B, struct termios2)
    // <asm-generic/termbits.h>
    static let CBAUD: UInt32 = 0o010017
    static let BOTHER: UInt32 = 0o010000
    static let IBSHIFT: UInt32 = 16
    #endif

    #if canImport(Darwin)
    static let TIOCOUTQ: UInt = 0x4004_7473        // _IOR('t', 115, int)
    #else
    static let TIOCOUTQ: UInt = 0x5411
    #endif

    /// Bytes the driver still holds for sending, or nil if it cannot say.
    static func outputQueued(fd: Int32) -> Int? {
        var count: Int32 = 0
        return ioctl(fd, TIOCOUTQ, &count) == 0 ? Int(count) : nil
    }

    static let TIOCM_DTR: Int32 = 0x002
    static let TIOCM_RTS: Int32 = 0x004

    /// Puts the terminal in raw 8N1 mode with no flow control and no
    /// hang-up on close, then applies `baudRate`.
    ///
    /// HUPCL is cleared on purpose: with it set, the driver drops DTR and RTS
    /// when the port closes, and on boards with the ESP32 auto-reset circuit
    /// that edge can reset the chip.
    static func configureRaw(fd: Int32, baudRate: Int) throws {
        var tio = termios()
        guard tcgetattr(fd, &tio) == 0 else { throw SerialPortError.configure(errno: errno, what: "tcgetattr") }
        cfmakeraw(&tio)
        tio.c_cflag |= tcflag_t(CREAD | CLOCAL)
        tio.c_cflag &= ~tcflag_t(PARENB | CSTOPB | CSIZE | HUPCL)
        tio.c_cflag |= tcflag_t(CS8)
        #if canImport(Darwin)
        tio.c_cflag &= ~tcflag_t(CRTSCTS | CCTS_OFLOW | CRTS_IFLOW | CDTR_IFLOW | CDSR_OFLOW | CCAR_OFLOW)
        #else
        tio.c_cflag &= ~tcflag_t(CRTSCTS)
        #endif
        tio.c_iflag &= ~tcflag_t(IXON | IXOFF | IXANY)
        // Non-blocking descriptor; VMIN/VTIME only matter for blocking reads.
        withUnsafeMutableBytes(of: &tio.c_cc) { cc in
            cc[Int(VMIN)] = 0
            cc[Int(VTIME)] = 0
        }
        #if canImport(Darwin)
        // A placeholder standard speed; the real one goes in with IOSSIOSPEED,
        // which accepts any rate and must be reapplied after every tcsetattr.
        cfsetspeed(&tio, speed_t(B9600))
        #endif
        guard tcsetattr(fd, TCSANOW, &tio) == 0 else { throw SerialPortError.configure(errno: errno, what: "tcsetattr") }
        try setBaudRate(fd: fd, baudRate)
    }

    /// Sets any baud rate, standard or not.
    static func setBaudRate(fd: Int32, _ baudRate: Int) throws {
        guard baudRate > 0, baudRate <= 12_000_000 else { throw SerialPortError.unsupportedBaudRate(baudRate) }
        #if canImport(Darwin)
        var speed = speed_t(baudRate)
        if ioctl(fd, IOSSIOSPEED, &speed) != 0 {
            let error = errno
            // Pseudo-terminals (and drivers without IOSSIOSPEED) refuse it
            // with ENOTTY. macOS termios speeds are plain numbers, so
            // tcsetattr carries the rate there.
            var tio = termios()
            guard error == ENOTTY, tcgetattr(fd, &tio) == 0, cfsetspeed(&tio, speed_t(baudRate)) == 0,
                  tcsetattr(fd, TCSANOW, &tio) == 0 else {
                throw SerialPortError.configure(errno: error, what: "IOSSIOSPEED \(baudRate)")
            }
        }
        // Ask the driver to hand over received bytes after 1 ms instead of
        // its default batching; the board protocol is latency-sensitive.
        var latency: UInt = 1000
        _ = ioctl(fd, IOSSDATALAT, &latency)
        #else
        // termios2 with BOTHER takes the rate as a number, so every rate goes
        // the same way and nothing depends on which Bxxx constants (or which
        // glibc speed_t encoding) this system has.
        var t2 = Termios2()
        guard ioctl(fd, TCGETS2, &t2) == 0 else { throw SerialPortError.configure(errno: errno, what: "TCGETS2") }
        t2.c_cflag &= ~(CBAUD | (CBAUD << IBSHIFT))
        t2.c_cflag |= BOTHER | (BOTHER << IBSHIFT)
        t2.c_ispeed = UInt32(baudRate)
        t2.c_ospeed = UInt32(baudRate)
        guard ioctl(fd, TCSETS2, &t2) == 0 else {
            throw SerialPortError.configure(errno: errno, what: "TCSETS2 \(baudRate)")
        }
        #endif
    }

    /// Reads back the rate the driver is actually using.
    static func baudRate(fd: Int32) -> Int? {
        #if canImport(Darwin)
        var tio = termios()
        guard tcgetattr(fd, &tio) == 0 else { return nil }
        return Int(cfgetospeed(&tio))
        #else
        var t2 = Termios2()
        guard ioctl(fd, TCGETS2, &t2) == 0 else { return nil }
        return Int(t2.c_ospeed)
        #endif
    }

    static func modemBits(fd: Int32) throws -> Int32 {
        var bits: Int32 = 0
        guard ioctl(fd, TIOCMGET, &bits) == 0 else { throw SerialPortError.modemControl(errno: errno) }
        return bits
    }

    /// Writes DTR and RTS in one ioctl so the reset circuit never sees an
    /// in-between combination.
    static func setModemLines(fd: Int32, dtr: Bool, rts: Bool) throws {
        var bits = try modemBits(fd: fd)
        bits = dtr ? bits | TIOCM_DTR : bits & ~TIOCM_DTR
        bits = rts ? bits | TIOCM_RTS : bits & ~TIOCM_RTS
        guard ioctl(fd, TIOCMSET, &bits) == 0 else { throw SerialPortError.modemControl(errno: errno) }
    }
}

#if !canImport(Darwin)
/// Linux `struct termios2` from <asm-generic/termbits.h> (44 bytes; the same
/// layout on x86_64 and arm64).
struct Termios2 {
    var c_iflag: UInt32 = 0
    var c_oflag: UInt32 = 0
    var c_cflag: UInt32 = 0
    var c_lflag: UInt32 = 0
    var c_line: UInt8 = 0
    var c_cc: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
               UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
        (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    var c_ispeed: UInt32 = 0
    var c_ospeed: UInt32 = 0
}
#endif
#endif
