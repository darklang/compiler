-- Render release notes and checksum the UTF-8 bytes of the resulting HTML.
import qualified Data.ByteString as B
import Data.List (intercalate,stripPrefix)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import System.Environment

inline :: String -> String
inline [] = []
inline ('*':'*':rest) | (text,'*':'*':xs) <- break (=='*') rest =
  "<strong>" ++ inline text ++ "</strong>" ++ inline xs
inline ('`':rest) | (text,'`':xs) <- break (=='`') rest =
  "<code>" ++ inline text ++ "</code>" ++ inline xs
inline ('[':rest) | (label,']':'(':url) <- break (==']') rest,
                    (dest,')':xs) <- break (==')') url =
  "<a href=\"" ++ dest ++ "\">" ++ label ++ "</a>" ++ inline xs
inline ('&':xs) = "&amp;" ++ inline xs
inline ('<':xs) = "&lt;" ++ inline xs
inline ('>':xs) = "&gt;" ++ inline xs
inline (x:xs) = x : inline xs

render :: [String] -> String
render [] = []
render ("":xs) = render xs
render (line:xs)
  | Just title <- stripPrefix "## " line = "<h2>" ++ inline title ++ "</h2>\n" ++ render xs
  | Just _ <- stripPrefix "- " line =
      let (items,rest) = span ((=="- ") . take 2) (line:xs)
          item s = "<li>" ++ inline (drop 2 s) ++ "</li>\n"
      in "<ul>\n" ++ concatMap item items ++ "</ul>\n" ++ render rest
  | otherwise = "<p>" ++ inline line ++ "</p>\n" ++ render xs

main :: IO ()
main = do
  [arg] <- getArgs
  let note i = "## Release " ++ i ++ "\n\nRead **changes** & [notes](/docs/" ++ i
               ++ ").\n\n- Fix `a < b`\n- Test **build** ✓"
      source = intercalate "\n\n" [note (show i) | i <- [1..read arg :: Int]]
      bytes = encodeUtf8 (T.pack (render (lines source)))
  print (B.foldl' (\h b -> (h*131 + fromIntegral b) `mod` 1000000007) (0::Int) bytes)
