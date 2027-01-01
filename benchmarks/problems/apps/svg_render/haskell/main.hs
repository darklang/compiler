-- Parse SVG tags and sample the topmost opaque shape at each pixel center.
import qualified Data.Map.Strict as M
import System.Environment
import Numeric (readHex)

data Shape = Shape !Int !Int !Int (Int -> Int -> Bool)

tag :: String -> (String,String -> String)
tag line = case words line of
  name:attrs ->
    let attr s = case break (=='=') s of
          (key,'=':'"':rest) -> (key,takeWhile (/='"') rest)
          _ -> error s
        fields = M.fromList (map attr attrs)
    in (name,(fields M.!))
  _ -> error line

shape :: String -> Shape
shape line = case name of
  "<rect" -> let x = num "x"
                 y = num "y"
                 right = x + num "width"
             in Shape y (y + num "height") color (\i _ -> x<=i && i<right)
  "<circle" -> let x = num "cx"
                   y = num "cy"
                   r = num "r"
                   covers i j = let dx=2*(i-x)+1; dy=2*(j-y)+1 in dx*dx+dy*dy<=4*r*r
               in Shape (y-r) (y+r) color covers
  _ -> error name
  where (name,attr) = tag line
        num k = read (attr k) :: Int
        color = case readHex (drop 1 (attr "fill")) of
          [(v,"")] -> 16777216 + v
          _ -> error "invalid fill"

pixel :: Int -> Int -> [Shape] -> Int
pixel _ _ [] = 0
pixel x y (Shape _ _ c covers:rest) = if covers x y then c else pixel x y rest

main :: IO ()
main = do
  [source] <- getArgs
  let header:body = lines source
      (_,attr) = tag header
      shapes = case reverse body of
        "</svg>":entries -> map shape entries
        _ -> error "missing SVG closing tag"
      row totals y =
        let active = [s | s@(Shape top bottom _ _) <- shapes, top<=y, y<bottom]
            sample (n,h) x = let c = pixel x y active
                                 n' = n + fromEnum (c/=0)
                                 h' = (h*131+c) `mod` 1000000007
                             in n' `seq` h' `seq` (n',h')
        in foldl' sample totals [0..read (attr "width")-1]
      (count,hash) = foldl' row (0,0) [0..read (attr "height")-1]
  putStrLn (show count ++ " " ++ show hash)
