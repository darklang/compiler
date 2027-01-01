-- Build a dated journal and write UTF-8 pages in the runner's private directory.
import qualified Data.ByteString as B
import Data.List (sort,stripPrefix)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import System.Environment
import Text.Printf (printf)

sample :: Int -> String
sample i = printf "2026-05-%02d\n# Field notes %d: tides & trails\n\n" (i*17 `mod` 28+1) i
        ++ printf "We followed the coast for %d km from the café.\n\n" (i `mod` 11+1)
        ++ "## At the crossing\nThe tide was < 1 m and the path was clear.\n"
        ++ "> Leave the gate as you found it.\n"

type Post = (String,String,[String])

parse :: String -> Post
parse source = case lines source of
  date:heading:body -> (date,drop 2 heading,body)
  _ -> error "invalid post"

escape :: String -> String
escape = concatMap entity
  where entity '&' = "&amp;"
        entity '<' = "&lt;"
        entity '>' = "&gt;"
        entity '"' = "&quot;"
        entity '\'' = "&#x27;"
        entity c = [c]

block :: String -> String
block "" = ""
block s
  | Just t <- stripPrefix "## " s = "<h2>" ++ escape t ++ "</h2>\n"
  | Just t <- stripPrefix "> " s = "<blockquote>" ++ escape t ++ "</blockquote>\n"
  | otherwise = "<p>" ++ escape s ++ "</p>\n"

publish :: String -> String -> String -> IO Int
publish name title body = do
  let html = "<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\"><title>"
          ++ title ++ "</title></head>\n<body><h1>" ++ title ++ "</h1>\n" ++ body ++ "</body></html>\n"
      bytes = encodeUtf8 (T.pack html)
  B.writeFile name bytes
  pure (B.foldl' (\h b -> (31*h + fromIntegral b) `mod` 1000000007) 0 bytes)

post :: Int -> Post -> IO (String,Int)
post i (date,heading,body) = do
  let name = "post-" ++ show i ++ ".html"
      title = escape heading
      stamp = "<time>" ++ escape date ++ "</time>"
  h <- publish name title (stamp ++ "\n" ++ concatMap block body ++ "<a href=\"index.html\">Journal</a>\n")
  pure ("<li>" ++ stamp ++ " <a href=\"" ++ name ++ "\">" ++ title ++ "</a></li>\n", h)

main :: IO ()
main = do
  [arg] <- getArgs
  let posts = reverse (sort [parse (sample i) | i <- [1..read arg]])
  entries <- sequence (zipWith post [1..] posts)
  index <- publish "index.html" "Journal" ("<ol>\n" ++ concatMap fst entries ++ "</ol>\n")
  print (index + sum (map snd entries))
