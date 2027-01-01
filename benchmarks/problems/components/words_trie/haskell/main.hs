-- Insert and query generated words in a low-nibble-first trie.
import qualified Data.IntMap.Strict as M
import System.Environment

data Trie = Node !Int !(M.IntMap Trie)

slots :: Int -> [Int]
slots n = concatMap (\c -> let (hi,lo) = fromEnum c `divMod` 16 in [lo,hi]) ("word" ++ show n)

empty :: Trie
empty = Node 0 M.empty

insert :: Trie -> [Int] -> Trie
insert (Node count children) [] = Node (count+1) children
insert (Node count children) (k:ks) = Node count (M.insert k child children)
  where child = insert (M.findWithDefault empty k children) ks

frequency :: Trie -> [Int] -> Int
frequency (Node count _) [] = count
frequency (Node _ children) (k:ks) = maybe 0 (`frequency` ks) (M.lookup k children)

main :: IO ()
main = do
  [n,v] <- map read <$> getArgs
  let root = foldl' insert empty [slots (i*31 `mod` v) | i <- [n,n-1..1]]
      step h i = (h*131 + frequency root (slots i)) `mod` 1000000007
  print (foldl' step 1 [v,v-1..0])
