-- Search Myers diagonals and coalesce small equalities before rendering.
import Data.Array.Unboxed
import qualified Data.IntMap.Strict as M
import System.Environment

checksum :: String -> Int
checksum = foldl' (\h c -> (h * 131 + fromEnum c) `mod` 1000000007) 0

data Chunk = Same String | Change String String

diff :: String -> String -> [Chunk]
diff old fresh = layer 0 0 (M.singleton 1 (0,[]))
  where
    m = length old
    n = length fresh
    a = listArray (0,m-1) old :: UArray Int Char
    b = listArray (0,n-1) fresh :: UArray Int Char
    layer d k frontier
      | stop == m && stop-k == n = path
      | k == d = layer (d+1) (-d-1) next
      | otherwise = layer d (k+2) next
      where
        (x,del) = frontier M.! (k-1)
        (y,ins) = frontier M.! (k+1)
        (start,edits)
          | d == 0 = (0,[])
          | k == -d || (k /= d && x < y) = (y,Change "" [b!(y-k-1)] : ins)
          | otherwise = (x+1,Change [a!x] "" : del)
        snake j | j < m && j-k < n && a!j == b!(j-k) = snake (j+1)
                | otherwise = j
        stop = snake start
        path | stop == start = edits
             | otherwise = Same [a!j | j <- [start..stop-1]] : edits
        next = M.insert k (stop,path) frontier

merge, clean :: [Chunk] -> Chunk -> [Chunk]
merge (Change c d:xs) (Change a b) = Change (a++c) (b++d) : xs
merge xs x = x:xs
clean (Same s:Change a b:xs) (Change c d)
  | length s <= min (max (length a) (length b)) (max (length c) (length d)) =
    clean xs (Change (a++s++c) (b++s++d))
clean xs x = x:xs

render :: Chunk -> String
render (Same s) = s
render (Change a b) = tag "del" a ++ tag "ins" b
  where tag _ "" = ""
        tag t s = "<" ++ t ++ ">" ++ s ++ "</" ++ t ++ ">"

main :: IO ()
main = do
  [arg] <- getArgs
  let copies = concat . replicate (read arg)
      path = diff (copies "Status X.Y\nRemove !!!\nAppend here\n")
                  (copies "Status A.B\nRemove \nAppend here+++\n")
      chunks = reverse (foldl' clean [] (foldl' merge [] path))
  print (checksum (concatMap render chunks))
