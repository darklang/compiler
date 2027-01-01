-- Shorten CSS box values and colors and group adjacent identical rules.
import Data.Char (isSpace,toLower)
import Data.List (dropWhileEnd,intercalate)
import System.Environment

checksum :: String -> Int
checksum = foldl' (\h c -> (h * 131 + fromEnum c) `mod` 1000000007) 0

parts :: Char -> String -> [String]
parts delim s = case break (==delim) s of
  (part,rest) -> let text = dropWhile isSpace (dropWhileEnd isSpace part)
                 in [text | not (null text)] ++ if null rest then [] else parts delim (drop 1 rest)

compact :: String -> String
compact field = case parts ':' field of
  [key,value] -> key ++ ":" ++ case key of
    "color" -> color (map toLower value)
    "background-color" -> color (map toLower value)
    "margin" -> box value
    "padding" -> box value
    _ -> value
  _ -> error field
  where
    color ['#',a,b,c,d,e,f] | a==b && c==d && e==f = ['#',a,c,e]
    color v = v
    box v = unwords $ case map (\s -> if s=="0px" then "0" else s) (words v) of
      [a,b,c,d] | b==d -> if a/=c then [a,b,c] else if a/=b then [a,b] else [a]
      sides -> sides

type Rule = (String,String)
add :: [Rule] -> String -> [Rule]
add rules block = case reverse (parts '/' block) of
  text:_ | [headings,body] <- parts '{' text ->
    let selectors = intercalate "," (map (intercalate ">" . parts '>') (parts ',' headings))
        declarations = intercalate ";" (map compact (parts ';' body))
    in case rules of
      (prev,d):rest | d==declarations -> (prev ++ "," ++ selectors,d):rest
      _ -> (selectors,declarations):rules
  _ -> error block

main :: IO ()
main = do
  [source] <- getArgs
  let rules = reverse (foldl' add [] (parts '}' source))
      output = concat [s ++ "{" ++ d ++ "}" | (s,d) <- rules]
  putStrLn (show (length rules) ++ " " ++ show (checksum output))
