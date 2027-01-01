-- A* on open and closed wall grids with a binary min-heap of (score, cell).
import Control.Monad
import Data.Array.IO
import System.Environment

solve :: Int -> Bool -> IO String
solve n closed = do
  let h x y = 2*(n-1)-x-y
  dist <- newArray (0,n*n-1) maxBound :: IO (IOUArray Int Int)
  heap <- newArray_ (1,4*n*n+1) :: IO (IOArray Int (Int,Int))
  writeArray dist 0 0
  writeArray heap 1 (h 0 0,0)
  let rise :: Int -> (Int,Int) -> IO ()
      rise 1 key = writeArray heap 1 key
      rise i key = do
        let parent = i `div` 2
        up <- readArray heap parent
        if key < up then writeArray heap i up >> rise parent key else writeArray heap i key
      sink :: Int -> Int -> (Int,Int) -> IO ()
      sink size i key
        | i*2 > size = writeArray heap i key
        | otherwise = do
            let j = i*2
            left <- readArray heap j
            right <- if j < size then readArray heap (j+1) else pure left
            let (child,k) = if right < left then (right,j+1) else (left,j)
            if child < key then writeArray heap i child >> sink size k key else writeArray heap i key
      visit :: Int -> Int -> (Int,Int) -> IO Int
      visit cost size (x,y)
        | x<0 || y<0 || x>=n || y>=n = pure size
        | x `mod` 5 == 2 && x<n-1 && (closed || y/=gap) = pure size
        | otherwise = do
            let cell = y*n+x
            old <- readArray dist cell
            if old <= cost then pure size else do
              writeArray dist cell cost
              rise (size+1) (cost+h x y,cell)
              pure (size+1)
        where gap = if x `mod` 10 == 2 then n-1 else 0
      search :: Int -> IO String
      search 0 = pure "unreachable"
      search size = do
        (score,cell) <- readArray heap 1
        readArray heap size >>= sink (size-1) 1
        let (y,x) = cell `divMod` n
            cost = score - h x y
        old <- readArray dist cell
        if cell == n*n-1 then pure (show cost)
        else if old /= cost then search (size-1)
        else foldM (visit (cost+1)) (size-1) [(x-1,y),(x+1,y),(x,y-1),(x,y+1)] >>= search
  search 1

main :: IO ()
main = do
  [n] <- map read <$> getArgs
  mapM (solve n) [False,True] >>= putStrLn . unwords
