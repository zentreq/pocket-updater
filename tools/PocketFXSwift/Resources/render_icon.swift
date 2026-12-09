// Reproducible vector rendition of the approved cream/black Wingman motif.
// Transparent exterior, no white square at the corners.
import AppKit
import CoreGraphics
import Foundation
let size=1024
let ctx=CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:size*4,
    space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.setAllowsAntialiasing(true);ctx.setShouldAntialias(true)
ctx.translateBy(x:0,y:1024);ctx.scaleBy(x:1,y:-1)
let tile=CGPath(roundedRect:CGRect(x:40,y:40,width:944,height:944),cornerWidth:222,cornerHeight:222,transform:nil)
ctx.saveGState();ctx.addPath(tile);ctx.clip()
let gradient=CGGradient(colorsSpace:CGColorSpace(name:CGColorSpace.sRGB)!,
    colors:[CGColor(red:0.98,green:0.967,blue:0.943,alpha:1),CGColor(red:0.935,green:0.914,blue:0.874,alpha:1)] as CFArray,locations:[0,1])!
ctx.drawLinearGradient(gradient,start:CGPoint(x:512,y:40),end:CGPoint(x:512,y:984),options:[])
ctx.restoreGState()
ctx.setStrokeColor(CGColor(red:0.055,green:0.055,blue:0.055,alpha:1))
ctx.setLineWidth(34);ctx.setLineCap(.round);ctx.setLineJoin(.round)
ctx.strokeEllipse(in:CGRect(x:172,y:172,width:680,height:680))
ctx.beginPath();ctx.move(to:CGPoint(x:357,y:369));ctx.addLine(to:CGPoint(x:357,y:550))
ctx.addCurve(to:CGPoint(x:512,y:702),control1:CGPoint(x:357,y:653),control2:CGPoint(x:411,y:702))
ctx.addCurve(to:CGPoint(x:667,y:550),control1:CGPoint(x:613,y:702),control2:CGPoint(x:667,y:653))
ctx.addLine(to:CGPoint(x:667,y:369));ctx.strokePath()
ctx.beginPath();ctx.move(to:CGPoint(x:512,y:511));ctx.addLine(to:CGPoint(x:512,y:285))
ctx.move(to:CGPoint(x:451,y:346));ctx.addLine(to:CGPoint(x:512,y:285));ctx.addLine(to:CGPoint(x:573,y:346));ctx.strokePath()
let bitmap=NSBitmapImageRep(cgImage:ctx.makeImage()!)
try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments[1]))

