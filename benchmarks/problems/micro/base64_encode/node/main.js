// Encode the padded byte vector once and check every character.
const n = Number(process.argv[2]);
const raw = Buffer.from("Dark!#$%1234".repeat(n) + "x");
const expected = "RGFyayEjJCUxMjM0".repeat(n) + "eA==";
if (raw.toString("base64") !== expected) throw Error("Base64 encode mismatch");
console.log(raw.length);
