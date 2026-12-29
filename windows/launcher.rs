#![no_std]
#![no_main]
#![windows_subsystem = "windows"]
use core::{ffi::c_void,panic::PanicInfo,ptr};
type Handle=*mut c_void;
#[repr(C)]struct Startup{cb:u32,reserved:*mut u16,desktop:*mut u16,title:*mut u16,x:u32,y:u32,w:u32,h:u32,chars_x:u32,chars_y:u32,fill:u32,flags:u32,show:u16,reserved_count:u16,reserved_bytes:*mut u8,input:Handle,output:Handle,error:Handle}
#[repr(C)]struct Info{process:Handle,thread:Handle,pid:u32,tid:u32}
#[link(name="kernel32")]
unsafe extern "system"{
 fn GetModuleFileNameW(module:Handle,path:*mut u16,size:u32)->u32;
 fn GetFileAttributesW(path:*const u16)->u32;
 fn GetLastError()->u32;
 fn CreateFileW(path:*const u16,access:u32,share:u32,security:Handle,creation:u32,flags:u32,template:Handle)->Handle;
 fn ReadFile(handle:Handle,buffer:*mut u8,len:u32,read:*mut u32,overlapped:Handle)->i32;
 fn GetCommandLineW()->*const u16;
 fn SetEnvironmentVariableW(name:*const u16,value:*const u16)->i32;
 fn CreateProcessW(app:*const u16,command:*mut u16,process_attr:Handle,thread_attr:Handle,inherit:i32,flags:u32,env:Handle,cwd:*const u16,startup:*mut Startup,info:*mut Info)->i32;
 fn WaitForSingleObject(handle:Handle,timeout:u32)->u32;
 fn GetExitCodeProcess(handle:Handle,code:*mut u32)->i32;
 fn CloseHandle(handle:Handle)->i32;
 fn ExitProcess(code:u32)->!;
}
#[link(name="user32")]
unsafe extern "system"{fn MessageBoxW(hwnd:Handle,text:*const u16,caption:*const u16,flags:u32)->i32;}
static mut TAG:[u8;64]=[0;64];
static mut MODULE:[u16;32768]=[0;32768];
static mut RUNTIME:[u16;32768]=[0;32768];
static mut COMMAND:[u16;32768]=[0;32768];
static mut APP:[u16;32768]=[0;32768];
unsafe fn ascii(out:*mut u16,at:&mut usize,s:&[u8]){for c in s{if *at>=32760{ExitProcess(2)}out.add(*at).write(*c as u16);*at+=1;}out.add(*at).write(0);}
unsafe fn copy(out:*mut u16,at:&mut usize,src:*const u16,count:usize){let mut i=0;while i<count{if *at>=32760{ExitProcess(2)}out.add(*at).write_volatile(src.add(i).read_volatile());*at+=1;i+=1;}out.add(*at).write(0);}
unsafe fn stable_tag(tag:*const u8,len:usize)->bool{
 if len<6||tag.read()!=b'v'{return false}let mut groups=0;let mut digits=0;let mut first=0u8;let mut i=1usize;
 while i<len{let c=tag.add(i).read();if c==b'.'{if digits==0||digits>9||(digits>1&&first==b'0'){return false}groups+=1;digits=0;}else if c>=b'0'&&c<=b'9'{if digits==0{first=c;}digits+=1;}else{return false}i+=1;}
 groups==2&&digits>0&&digits<=9&&!(digits>1&&first==b'0')
}
unsafe fn ascii_bytes(out:*mut u16,at:&mut usize,src:*const u8,count:usize){let mut i=0;while i<count{if *at>=32760{ExitProcess(2)}out.add(*at).write(src.add(i).read() as u16);*at+=1;i+=1;}out.add(*at).write(0);}
unsafe fn require_dir(path:*const u16){let a=GetFileAttributesW(path);if a==0xffffffff||(a&0x10)==0||(a&0x400)!=0{ExitProcess(6)}}
unsafe fn env(name:&[u16],value:*const u16){SetEnvironmentVariableW(name.as_ptr(),value);}
#[unsafe(no_mangle)]pub unsafe extern "system" fn mainCRTStartup()->!{
 let module=ptr::addr_of_mut!(MODULE).cast::<u16>();let runtime=ptr::addr_of_mut!(RUNTIME).cast::<u16>();let command=ptr::addr_of_mut!(COMMAND).cast::<u16>();let app=ptr::addr_of_mut!(APP).cast::<u16>();
 let len=GetModuleFileNameW(ptr::null_mut(),module,32768) as usize;if len==0||len>=32768{ExitProcess(2)}
 let mut root=len;while root>0&&module.add(root-1).read()!=92{root-=1;}if root==0{ExitProcess(2)}root-=1;
 let mut marker=0;copy(app,&mut marker,module,root);ascii(app,&mut marker,b"\\MANGOnotes-update.pending");
 let present=GetFileAttributesW(app)!=0xffffffff;let last=GetLastError();
 if present||(last!=2&&last!=3){let mut m=0;ascii(command,&mut m,b"An update is in progress or needs recovery. Wait until it finishes. If interrupted, see RECOVERY.txt in %LOCALAPPDATA%\\MANGOnotes\\update\\ready.");let mut t=0;ascii(runtime,&mut t,b"MANGOnotes");MessageBoxW(ptr::null_mut(),command,runtime,0x30);ExitProcess(5)}
 // Installed versioned layout: pointer is a strictly bounded ASCII tag,
 // never a path. Missing pointer means legacy/Portable layout only.
 let mut p=0;copy(app,&mut p,module,root);ascii(app,&mut p,b"\\portable.mode");let portable=GetFileAttributesW(app)!=0xffffffff;
 p=0;copy(app,&mut p,module,root);ascii(app,&mut p,b"\\active-version.txt");
 let attrs=GetFileAttributesW(app);let err=GetLastError();
 if !portable&&attrs!=0xffffffff{
  if (attrs&(0x10|0x400))!=0{ExitProcess(6)}
  let h=CreateFileW(app,0x80000000,1,ptr::null_mut(),3,0x00200000,ptr::null_mut());if h as isize == -1{ExitProcess(6)}
  let tag=ptr::addr_of_mut!(TAG).cast::<u8>();let mut len=0u32;let ok=ReadFile(h,tag,64,&mut len,ptr::null_mut());CloseHandle(h);
  if ok==0||len>=64||!stable_tag(tag,len as usize){ExitProcess(6)}
  ascii(module,&mut root,b"\\versions");require_dir(module);ascii(module,&mut root,b"\\");ascii_bytes(module,&mut root,tag,len as usize);require_dir(module);
 }else if !portable{
  if err!=2&&err!=3{ExitProcess(6)}
  p=0;copy(app,&mut p,module,root);ascii(app,&mut p,b"\\versions");if GetFileAttributesW(app)!=0xffffffff{ExitProcess(6)}
  p=0;copy(app,&mut p,module,root);ascii(app,&mut p,b"\\.mango-update-root.lock");if GetFileAttributesW(app)!=0xffffffff{ExitProcess(6)}
 }
 let mut n=0;copy(runtime,&mut n,module,root);ascii(runtime,&mut n,b"\\runtime");
 env(&[68,79,84,78,69,84,95,82,79,79,84,0],runtime);
 env(&[68,79,84,78,69,84,95,82,79,79,84,95,88,54,52,0],runtime);
 env(&[68,79,84,78,69,84,95,77,85,76,84,73,76,69,86,69,76,95,76,79,79,75,85,80,0],[48u16,0].as_ptr());
 let mut a=0;copy(app,&mut a,runtime,n);ascii(app,&mut a,b"\\dotnet.exe");
 let mut c=0;ascii(command,&mut c,b"\"");copy(command,&mut c,app,a);ascii(command,&mut c,b"\" \"");copy(command,&mut c,module,root);ascii(command,&mut c,b"\\MANGOnotes.dll\"");
 let original=GetCommandLineW();let mut offset=0;
 if original.read()==34{offset=1;while original.add(offset).read()!=0&&original.add(offset).read()!=34{offset+=1;}if original.add(offset).read()==34{offset+=1;}}
 else{while original.add(offset).read()!=0&&original.add(offset).read()!=32{offset+=1;}}
 let mut tail=0;while original.add(offset+tail).read()!=0{tail+=1;}copy(command,&mut c,original.add(offset),tail);
 let mut startup:Startup=core::mem::zeroed();startup.cb=core::mem::size_of::<Startup>() as u32;
 let mut info:Info=core::mem::zeroed();
 if CreateProcessW(app,command,ptr::null_mut(),ptr::null_mut(),0,0x08000000,ptr::null_mut(),ptr::null(),&mut startup,&mut info)==0{ExitProcess(3)}
 WaitForSingleObject(info.process,0xffffffff);let mut code=0;GetExitCodeProcess(info.process,&mut code);CloseHandle(info.thread);CloseHandle(info.process);ExitProcess(code)
}
#[panic_handler]fn panic(_: &PanicInfo)->!{unsafe{ExitProcess(1)}}
