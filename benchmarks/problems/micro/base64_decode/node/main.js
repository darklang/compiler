// Decode a padded Base64 string and check every output byte.
const n = Number(process.argv[2]);
const encoded = "RGFyayEjJCUxMjM0".repeat(n) + "eA==";
const expected = Buffer.from("Dark!#$%1234".repeat(n) + "x");
const bytes = Buffer.from(encoded, "base64");
if (!bytes.equals(expected)) throw Error("Base64 decode mismatch");
console.log(bytes.length);
