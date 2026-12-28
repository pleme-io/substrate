import http.client
import http.cookiejar
import http.cookies
import imaplib
import inspect
import io
import poplib
import socket
import ssl
import sys
import tarfile


def refused(attempt):
    try:
        attempt()
    except Exception:
        return True
    return False


class Reply:
    def __init__(self, raw):
        self.raw = raw

    def makefile(self, *_):
        return io.BytesIO(self.raw)


def read(raw):
    response = http.client.HTTPResponse(Reply(b"HTTP/1.1 200 OK\r\n" + raw))
    response.begin()
    return response.read()


def cookie_with_a_second_attribute():
    cookie = http.cookies.SimpleCookie()
    cookie["a"] = "b"
    cookie["a"]["path"] = "/; Domain=other"
    return cookie.output()


class Mailbox(poplib.POP3):
    def __init__(self):
        self._debugging = 0
        self.sock = type("Sink", (), {"sendall": lambda *_: None})()


def has(function, text):
    return text in inspect.getsource(function)


fixed = {
    "CVE-2025-15367": refused(lambda: Mailbox()._putcmd("USER a\r\nDELE 1")),
    "CVE-2026-103995": refused(
        lambda: read(b"Transfer-Encoding: chunked\r\n\r\n0x3\r\nabc\r\n0\r\n\r\n")
    ),
    "CVE-2026-107784": has(tarfile._get_filtered_attrs, "splitdrive"),
    "CVE-2026-115559": has(imaplib.IMAP4.starttls, "untagged_responses = {}"),
    "CVE-2026-115791": has(tarfile.main, "_remove_sys_path0"),
    "CVE-2026-116566": refused(lambda: socket.getaddrinfo("localhost\0x", 80)),
    "CVE-2026-124249": has(http.cookiejar.CookieJar._cookie_from_cookie_tuple, "policy"),
    "CVE-2026-147483": refused(
        lambda: read(b"Content-Length: 3\r\nContent-Length: 5\r\n\r\nabcde")
    ),
    "CVE-2026-16052": refused(cookie_with_a_second_attribute),
    "CVE-2026-19552": has(ssl.get_server_certificate, "check_hostname"),
}

wanted = sys.argv[1:]
for cve in wanted:
    if not fixed[cve]:
        print(f"open: {cve}")
sys.exit(any(not fixed[cve] for cve in wanted))
