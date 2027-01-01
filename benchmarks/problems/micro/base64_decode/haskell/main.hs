-- Decode Base64 quartets and verify the complete byte sequence.
import Data.Array.Unboxed
import Data.Bits
import System.Environment

table :: UArray Char Int
table = accumArray (\_ v -> v) (-1) ('\0','\255') $
  ('=',0) : zip "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/" [0..]

decode :: String -> String
decode [] = []
decode (a:b:c:d:rest) = map byte shifts ++ decode rest
  where bits = foldl' (\acc key -> acc * 64 + table ! key) 0 [a,b,c,d]
        byte n = toEnum ((bits `shiftR` n) .&. 255)
        shifts | c == '=' = [16]
               | d == '=' = [16,8]
               | otherwise = [16,8,0]
decode _ = error "incomplete quartet"

main :: IO ()
main = do
  [arg] <- getArgs
  let n = read arg
      raw = concat (replicate n "Dark!#$%1234") ++ "x"
      encoded = concat (replicate n "RGFyayEjJCUxMjM0") ++ "eA=="
  if decode encoded == raw then print (length raw) else fail "decode mismatch"
