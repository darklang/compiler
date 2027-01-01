-- Merge weighted postings to rank Boolean clauses and exclusions.
import Data.Char (toLower)
import Data.List (intercalate,sortOn)
import qualified Data.Map.Strict as M
import System.Environment

type Hits = [(Int,Int)]
type Index = M.Map String Hits
data Operation = Union | Intersect | Exclude deriving Eq

split :: Char -> String -> [String]
split c s = case break (==c) s of
  (x,[]) -> [x]
  (x,_:rest) -> x:split c rest

add :: Index -> (Int,String) -> Index
add index (doc,row) = case split '\t' (map toLower row) of
  [title,body] -> field 1 (field 3 index title) body
  _ -> error row
  where
    field weight start text = foldl' (\acc key -> M.alter (Just . bump) key acc) start (words text)
      where bump (Just ((d,s):rest)) | doc==d = (d,s+weight):rest
            bump hits = (doc,weight):maybe [] id hits

merge :: Operation -> Hits -> Hits -> Hits
merge Union [] b = b
merge _ [] _ = []
merge Intersect _ [] = []
merge _ a [] = a
merge op a@(l@(x,s):xs) b@(r@(y,t):ys)
  | x==y = [(x,s+t) | op/=Exclude] ++ merge op xs ys
  | x>y = [l | op/=Intersect] ++ merge op xs b
  | otherwise = [r | op==Union] ++ merge op a ys

search :: Index -> String -> String
search index q = show (length matches) ++ "[" ++ intercalate "," best ++ "]"
  where
    postings term = M.findWithDefault [] term index
    weighted term = let hits = postings term
                        factor = 10000 `div` (1+length hits)
                    in [(d,s*factor) | (d,s) <- hits]
    step hits ('-':term) = merge Exclude hits (postings term)
    step hits term = merge Intersect hits (weighted term)
    clause s = case words s of
      [] -> []
      term:terms -> foldl' step (weighted term) terms
    matches = foldl' (merge Union) [] (map clause (split '|' (map toLower q)))
    best = [show d ++ ":" ++ show score | (d,score) <- take 5 (sortOn (\(d,s) -> (-s,d)) matches)]

main :: IO ()
main = do
  [corpus,queries] <- getArgs
  let index = foldl' add M.empty (zip [0..] (lines corpus))
  putStrLn (intercalate ";" (map (search index) (split ';' queries)))
