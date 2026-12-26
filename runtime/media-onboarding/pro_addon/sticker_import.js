/* BotPilot Pro original browser-side import helper. No dependency or external request.
 * Root workbench can load this reviewed JS in its own authenticated local page.
 * Always validate the resulting raw Base64 at Python boundary.
 */
(function(g){
  "use strict";
  const INPUT_MAX=2*1024*1024,OUTPUT_MAX=128*1024,INPUT_EDGE=2048,OUTPUT_EDGE=512;
  function dimensions(bytes){
    if (!(bytes instanceof Uint8Array)||bytes.length<24||bytes.length>INPUT_MAX) throw new Error("图片文件必须为 2 MiB 以内的 PNG/JPG。");
    const dv=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength);
    const png=[137,80,78,71,13,10,26,10].every((v,i)=>bytes[i]===v);
    let w,h;
    if(png){
      if(dv.getUint32(8)!==13||String.fromCharCode(...bytes.slice(12,16))!=="IHDR") throw new Error("PNG 标头不正确。");
      w=dv.getUint32(16);h=dv.getUint32(20);
      // Reject animated PNG before browser decode. Structural backend check applies to output.
      let ended=false;
      for(let p=8;p+12<=bytes.length;){
        const n=dv.getUint32(p),end=p+12+n;
        if(end>bytes.length)throw new Error("PNG 文件不完整。");
        const tag=String.fromCharCode(...bytes.slice(p+4,p+8));
        if(["acTL","fcTL","fdAT"].includes(tag))throw new Error("不支持动画表情。");
        if(tag==="IEND"){if(n!==0||end!==bytes.length)throw new Error("PNG 结束标记异常。");ended=true;break;}
        p=end;
      }
      if(!ended)throw new Error("PNG 缺少结束标记。");
    }else if(bytes[0]===255&&bytes[1]===216){
      let p=2;
      const SOF=[0xc0,0xc1,0xc2]; // common baseline/extended/progressive JPEG only
      while(p+4<=bytes.length){
        if(bytes[p++]!==255)throw new Error("JPG 标记异常。");
        while(p<bytes.length&&bytes[p]===255)p++;
        const marker=bytes[p++];
        if(marker===0xda||marker===0xd9)break;
        if(marker===0xd8||marker===0||marker===0x01||(marker>=0xd0&&marker<=0xd7))throw new Error("JPG 标头异常。");
        if(p+2>bytes.length)throw new Error("JPG 数据不完整。");
        const n=dv.getUint16(p);
        if(n<2||p+n>bytes.length)throw new Error("JPG 数据不完整。");
        if(SOF.includes(marker)){
          if(n<8||bytes[p+2]!==8)throw new Error("仅支持 8 位静态 JPG。");
          h=dv.getUint16(p+3);w=dv.getUint16(p+5);break;
        }
        if(marker>=0xc0&&marker<=0xcf&&![0xc4,0xc8,0xcc].includes(marker))throw new Error("JPG 编码模式不受支持。");
        p+=n;
      }
    }else throw new Error("只允许 PNG 或 JPG/JPEG，不支持其他格式。");
    if(!Number.isInteger(w)||!Number.isInteger(h)||w<1||h<1||w>INPUT_EDGE||h>INPUT_EDGE||w*h>INPUT_EDGE*INPUT_EDGE)
      throw new Error("原图片宽高必须在 2048 像素以内。");
    return {width:w,height:h};
  }
  function canvasBlob(canvas){
    return new Promise((resolve,reject)=>canvas.toBlob(x=>x?resolve(x):reject(new Error("PNG 转换失败。")),"image/png"));
  }
  async function toBase64(blob){
    const b=new Uint8Array(await blob.arrayBuffer());let s="";
    for(let p=0;p<b.length;p+=8192)s+=String.fromCharCode(...b.subarray(p,p+8192));
    return btoa(s);
  }
  async function convertSticker(file){
    if(!file||typeof file.arrayBuffer!=="function"||!Number.isInteger(file.size)||file.size<24||file.size>INPUT_MAX)throw new Error("选择 2 MiB 以内的静态 PNG/JPG。");
    if(typeof createImageBitmap!=="function")throw new Error("当前浏览器不支持本地解码，请改用 Edge/Chrome 或安全 PNG。");
    const input=await file.arrayBuffer();dimensions(new Uint8Array(input)); // before decode
    const bitmap=await createImageBitmap(file);
    try {
      if(!bitmap.width||!bitmap.height||bitmap.width>INPUT_EDGE||bitmap.height>INPUT_EDGE)throw new Error("图片解码尺寸异常。");
      const canvas=document.createElement("canvas"),ctx=canvas.getContext("2d",{alpha:true});
      if(!ctx)throw new Error("浏览器 Canvas 不可用。");
      let n=Math.min(1,OUTPUT_EDGE/Math.max(bitmap.width,bitmap.height));
      for(let i=0;i<10;i++,n*=0.75){
        canvas.width=Math.max(1,Math.round(bitmap.width*n));canvas.height=Math.max(1,Math.round(bitmap.height*n));
        ctx.clearRect(0,0,canvas.width,canvas.height);ctx.drawImage(bitmap,0,0,canvas.width,canvas.height);
        const blob=await canvasBlob(canvas);
        if(blob.size<=OUTPUT_MAX)return {sticker_png_b64:await toBase64(blob),bytes:blob.size,width:canvas.width,height:canvas.height};
        if(Math.max(canvas.width,canvas.height)<=16)break;
      }
      throw new Error("缩放后仍超过 128 KiB，请选择较小的图片。");
    }finally{bitmap.close();}
  }
  g.BPStickerImport=Object.freeze({convertSticker,dimensions});
})(globalThis);
