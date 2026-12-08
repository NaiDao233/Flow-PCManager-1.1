using System;
using System.IO;
using System.Text;
using System.Security.Cryptography;

public static class SecurePackage {
 public const int SignatureSize=384;
 public const string Magic="HWPCSECURE000003";
 public sealed class Metadata{public long Start,CipherLength,PlainLength;public byte[] IV;}
 static byte[] Hex(string s){byte[] b=new byte[s.Length/2];for(int i=0;i<b.Length;i++)b[i]=Convert.ToByte(s.Substring(i*2,2),16);return b;}
 static void ReadExactly(Stream s,byte[] b){int p=0;while(p<b.Length){int n=s.Read(b,p,b.Length-p);if(n==0)throw new EndOfStreamException();p+=n;}}
 // A verified open handle denies concurrent writes/deletion for the whole setup session.
 // Reusing this handle avoids a second full-package signature pass at Install click.
 public sealed class VerifiedSession:IDisposable {
  readonly FileStream input;readonly Metadata metadata;readonly object gate=new object();
  internal VerifiedSession(string file){input=new FileStream(file,FileMode.Open,FileAccess.Read,FileShare.Read,1048576);try{metadata=VerifyStream(input);}catch{input.Dispose();throw;}}
  public void Extract(string destination,Action<double> report){lock(gate){ExtractVerified(input,metadata,destination,report);}}
  public void Dispose(){lock(gate){input.Dispose();}}
 }
 public static VerifiedSession OpenVerified(string file){return new VerifiedSession(file);}
 public static Metadata Verify(string file){using(var input=new FileStream(file,FileMode.Open,FileAccess.Read,FileShare.Read,1048576))return VerifyStream(input);}
 static Metadata VerifyStream(FileStream input){
  if(input.Length<SignatureSize+48)throw new InvalidDataException("签名缺失");
  long signedLength=input.Length-SignatureSize;
  input.Position=signedLength-48;byte[] footer=new byte[48];ReadExactly(input,footer);
  if(Encoding.ASCII.GetString(footer,32,16)!=Magic)throw new InvalidDataException("封装无效");
  long cipher=BitConverter.ToInt64(footer,16),plain=BitConverter.ToInt64(footer,24);
  if(plain!=BuildInfo.PayloadLength||plain<=0||plain>8589934592L||cipher<=0||cipher%16!=0||cipher!=((plain/16)+1)*16||cipher>=signedLength-48)throw new InvalidDataException("长度无效");
  input.Position=0;byte[] hash;using(var sha=SHA256.Create()){byte[] buffer=new byte[1048576];long remaining=signedLength;while(remaining>0){int n=input.Read(buffer,0,(int)Math.Min(remaining,buffer.Length));if(n<=0)throw new EndOfStreamException();sha.TransformBlock(buffer,0,n,buffer,0);remaining-=n;}sha.TransformFinalBlock(new byte[0],0,0);hash=sha.Hash;}
  byte[] signature=new byte[SignatureSize];ReadExactly(input,signature);
  using(var rsa=new RSACryptoServiceProvider()){rsa.PersistKeyInCsp=false;rsa.FromXmlString(BuildInfo.PublicKey);if(!rsa.VerifyHash(hash,CryptoConfig.MapNameToOID("SHA256"),signature))throw new CryptographicException("签名校验失败");}
  byte[] iv=new byte[16];Array.Copy(footer,iv,16);
  return new Metadata{Start=signedLength-48-cipher,CipherLength=cipher,PlainLength=plain,IV=iv};
 }
 public static void Extract(string source,string destination,Action<double> report){
  using(var session=OpenVerified(source))session.Extract(destination,report);
 }
 static void ExtractVerified(FileStream input,Metadata m,string destination,Action<double> report){
  bool created=false,success=false;
  try {
    input.Position=m.Start;
    byte[] a=Hex(BuildInfo.KeyA),b=Hex(BuildInfo.KeyB);for(int i=0;i<a.Length;i++)a[i]^=b[i];
    using(var aes=Aes.Create()){
     aes.KeySize=256;aes.Mode=CipherMode.CBC;aes.Padding=PaddingMode.PKCS7;aes.Key=a;aes.IV=m.IV;Array.Clear(a,0,a.Length);Array.Clear(b,0,b.Length);
     using(var output=new FileStream(destination,FileMode.CreateNew,FileAccess.Write,FileShare.None,1048576)){
      created=true;
      using(var bounded=new BoundedStream(input,m.CipherLength))using(var decrypted=new CryptoStream(bounded,aes.CreateDecryptor(),CryptoStreamMode.Read))using(var sha=SHA256.Create()){
       byte[] buffer=new byte[1048576];long copied=0;DateTime last=DateTime.MinValue;int n;
       while((n=decrypted.Read(buffer,0,buffer.Length))>0){copied+=n;if(copied>m.PlainLength)throw new InvalidDataException("解密长度无效");output.Write(buffer,0,n);sha.TransformBlock(buffer,0,n,buffer,0);if((DateTime.UtcNow-last).TotalMilliseconds>100){report((double)copied/m.PlainLength);last=DateTime.UtcNow;}}
       sha.TransformFinalBlock(new byte[0],0,0);if(copied!=m.PlainLength||BitConverter.ToString(sha.Hash).Replace("-","")!=BuildInfo.PayloadHash)throw new CryptographicException("安装载荷校验失败");
      }
      output.Flush(true);
     }
    }
   success=true;report(1);
  }finally{if(created&&!success)try{File.Delete(destination);}catch{}}
 }
 sealed class BoundedStream:Stream {
  readonly Stream source;long remaining;public BoundedStream(Stream source,long length){this.source=source;remaining=length;}
  public override int Read(byte[] b,int o,int c){if(remaining==0)return 0;int n=source.Read(b,o,(int)Math.Min(c,remaining));if(n<=0)throw new EndOfStreamException();remaining-=n;return n;}
  public override bool CanRead{get{return true;}}public override bool CanSeek{get{return false;}}public override bool CanWrite{get{return false;}}public override long Length{get{throw new NotSupportedException();}}public override long Position{get{throw new NotSupportedException();}set{throw new NotSupportedException();}}public override void Flush(){}public override long Seek(long o,SeekOrigin s){throw new NotSupportedException();}public override void SetLength(long v){throw new NotSupportedException();}public override void Write(byte[] b,int o,int c){throw new NotSupportedException();}
 }
}
