-- Parse quoted CSV, join service targets, and aggregate request outcomes.
import Data.List (intercalate)
import qualified Data.Map.Strict as M
import System.Environment

csv :: String -> [String]
csv = scan False []
  where
    scan _ acc [] = [reverse acc]
    scan True acc ('"':'"':rest) = scan True ('"':acc) rest
    scan quoted acc ('"':rest) = scan (not quoted) acc rest
    scan False acc (',':rest) = reverse acc : scan False [] rest
    scan quoted acc (c:rest) = scan quoted (c:acc) rest

data Totals = Totals !Int !Int !Int !Int

main :: IO ()
main = do
  [source] <- getArgs
  let (lookupRows,requests) = break null (lines source)
      services = M.fromList [(kind,(agency,read hours :: Int)) |
                              [kind,agency,hours] <- map csv lookupRows]
      add groups [_,borough,kind,elapsed]
        | Just (agency,target) <- M.lookup kind services =
          let update (Totals p o l t)
                | null elapsed = Totals (p+1) o l t
                | h <= target = Totals p (o+1) l (t+h)
                | otherwise = Totals p o (l+1) (t+h)
                where h = read elapsed
              key = borough ++ "/" ++ agency
          in M.alter (Just . update . maybe (Totals 0 0 0 0) id) key groups
      add groups _ = groups
      render (key,Totals p o l t) = intercalate "," (key:map show [p,o,l,t])
  putStrLn (intercalate ";" (map render (M.toList (foldl' add M.empty (map csv (drop 1 requests))))))
