-- Decode the generated JSON coordinate grammar, accepting either field order.
import Data.List (intercalate)
import System.Environment
import Text.Parsec
import Text.Parsec.String (Parser)

data Point = Point !Double !Double !Double

point :: Parser Point
point = do
  fields <- between (char '{') (char '}') (field `sepBy` char ',')
  let get key = maybe (fail "missing coordinate") pure (lookup key fields)
  Point <$> get "x" <*> get "y" <*> get "z"
  where
    field = do
      key <- between (char '"') (char '"') (many1 letter)
      _ <- char ':'
      number <- many1 (oneOf "-.0123456789")
      pure (key,read number)

document :: Parser [Point]
document = string "{\"coordinates\":[" *> (point `sepBy` char ',') <* string "]}" <* eof

main :: IO ()
main = do
  [arg] <- getArgs
  let pair = "{\"x\":2.0,\"y\":0.5,\"z\":0.25},{\"z\":-0.5,\"x\":1.25,\"y\":3.0}"
      source = "{\"coordinates\":[" ++ intercalate "," (replicate (read arg) pair) ++ "]}"
      total acc (Point x y z) = acc + x + 2*y + 4*z
  case parse document "coordinates" source of
    Left err -> fail (show err)
    Right ps -> print (truncate (4 * foldl' total 0 ps) :: Int)
