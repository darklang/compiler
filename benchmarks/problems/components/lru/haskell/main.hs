-- Promote and evict keys with a doubly linked list indexed by key.
import Control.Monad
import Data.Array.IO
import System.Environment

advance :: Int -> Int
advance x = (1103515245*x + 12345) `mod` 2147483648

main :: IO ()
main = do
  [capacity,requests] <- map read <$> getArgs
  let root = capacity * 10
  prev <- newArray (0,root) (-1) :: IO (IOUArray Int Int)
  next <- newArray (0,root) root :: IO (IOUArray Int Int)
  writeArray prev root root
  let link :: Int -> Int -> IO ()
      link a b = writeArray next a b >> writeArray prev b a
      promote :: Int -> Int -> IO Int
      promote size key = do
        p <- readArray prev key
        if p >= 0 then readArray next key >>= link p
        else when (size == capacity) $ do
          first <- readArray next root
          readArray next first >>= link root
          writeArray prev first (-1)
        lastKey <- readArray prev root
        link lastKey key
        link key root
        pure (if p >= 0 then size else min capacity (size+1))
      loop :: Int -> Int -> Int -> Int -> Int -> IO Int
      loop 0 _ _ _ hits = pure hits
      loop n a b size hits = do
        let x = advance a
            y = advance b
            key = y `mod` root
        size' <- promote size (x `mod` root)
        p <- readArray prev key
        when (p >= 0) $ void (promote size' key)
        loop (n-1) x y size' (hits + fromEnum (p >= 0))
  hits <- loop requests 0 1 0 0
  putStrLn (show hits ++ " " ++ show (requests-hits))
