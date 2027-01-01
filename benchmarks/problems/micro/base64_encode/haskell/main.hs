-- Encode byte triples and verify the padded result.
import Data.Array.Unboxed
import Data.Bits
import System.Environment

alphabet :: UArray Int Char
alphabet = listArray (0,63) "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

encode :: [Int] -> String
encode [] = []
encode (a:b:c:rest) = quartet a b c ++ encode rest
encode [a,b] = take 3 (quartet a b 0) ++ "="
encode [a] = take 2 (quartet a 0 0) ++ "=="

quartet :: Int -> Int -> Int -> String
quartet a b c = [alphabet ! ((bits `shiftR` n) .&. 63) | n <- [18,12,6,0]]
  where bits = a * 65536 + b * 256 + c

main :: IO ()
main = do
  [arg] <- getArgs
  let n = read arg
      raw = concat (replicate n "Dark!#$%1234") ++ "x"
      expected = concat (replicate n "RGFyayEjJCUxMjM0") ++ "eA=="
  if encode (map fromEnum raw) == expected then print (length raw) else fail "encode mismatch"
