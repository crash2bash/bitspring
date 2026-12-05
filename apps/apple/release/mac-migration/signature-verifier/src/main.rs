use minisign_verify::{PublicKey, Signature};
use std::{env, fs};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = env::args().skip(1).collect();
    let [key, signature, archive, version] = args.as_slice() else {
        return Err("expected public key, signature, archive, and version".into());
    };
    let key = PublicKey::decode(&fs::read_to_string(key)?)?;
    let signature = Signature::decode(&fs::read_to_string(signature)?)?;
    key.verify(&fs::read(archive)?, &signature, false)?;
    assert!(signature.trusted_comment().split('\t').any(|field| field == format!("version:{version}")));
    println!("Verified archive signature and signed version {version}");
    Ok(())
}
