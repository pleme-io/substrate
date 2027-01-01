use std::io::{Read, Write};
use std::net::TcpStream;

fn address(name: &str) -> Option<String> {
    match std::env::var(name) {
        Ok(url) => url
            .split("://")
            .nth(1)
            .and_then(|rest| rest.split('/').next())
            .map(|host| host.rsplit('@').next().unwrap_or(host).to_owned()),
        Err(_) if std::env::var("WT_SERVICES_REQUIRED").is_ok() => panic!("{name} is not set"),
        Err(_) => None,
    }
}

#[test]
fn nats_speaks_first() {
    let Some(at) = address("WT_NATS_URL") else { return };
    let mut head = [0u8; 5];
    TcpStream::connect(at).unwrap().read_exact(&mut head).unwrap();
    assert_eq!(&head, b"INFO ");
}

#[test]
fn postgres_answers_a_request_for_tls() {
    let Some(at) = address("WT_POSTGRES_URL") else { return };
    let mut line = TcpStream::connect(at).unwrap();
    line.write_all(&[0, 0, 0, 8, 4, 210, 22, 47]).unwrap();
    let mut answer = [0u8; 1];
    line.read_exact(&mut answer).unwrap();
    assert!(matches!(&answer, b"N" | b"S"));
}
