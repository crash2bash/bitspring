//! The macros of `bitspring-tauri-shim`: `#[command]`, `generate_handler!` and
//! `command_names!`. See that crate's README for why they exist.
//!
//! `#[command]` leaves the function as it is and adds a wrapper next to it, `__cmd__<name>`,
//! that takes the app and the arguments as one JSON object and answers in JSON, the way the
//! web UI sees a command through Tauri. `generate_handler!` turns a list of command paths into
//! one function that finds the wrapper by the command's name.

use heck::ToLowerCamelCase;
use proc_macro::TokenStream;
use proc_macro2::Span;
use quote::{format_ident, quote};
use syn::parse::{Parse, ParseStream};
use syn::punctuated::Punctuated;
use syn::{FnArg, Ident, ItemFn, LitStr, Pat, Path, Token, parse_macro_input};

/// What `#[command(...)]` may say. `async` changes nothing here (every call already blocks the
/// thread that makes it) but is accepted, as Tauri accepts it.
struct Options {
    snake_case: bool,
}

impl Parse for Options {
    fn parse(input: ParseStream) -> syn::Result<Self> {
        let mut snake_case = false;
        while !input.is_empty() {
            if input.peek(Token![async]) {
                input.parse::<Token![async]>()?;
            } else {
                let key: Ident = input.parse()?;
                if key != "rename_all" {
                    return Err(syn::Error::new(key.span(), "the shim knows `async` and `rename_all` only"));
                }
                input.parse::<Token![=]>()?;
                let value: LitStr = input.parse()?;
                snake_case = match value.value().as_str() {
                    "snake_case" => true,
                    "camelCase" => false,
                    _ => return Err(syn::Error::new(value.span(), "rename_all is \"camelCase\" or \"snake_case\"")),
                };
            }
            if !input.is_empty() {
                input.parse::<Token![,]>()?;
            }
        }
        Ok(Options { snake_case })
    }
}

/// `#[tauri::command]` / `#[tauri::command(async)]`: keep the function, and add its JSON
/// wrapper `__cmd__<name>(&AppHandle, &Value) -> Result<Value, Value>`.
///
/// Arguments that are `State<..>` or `AppHandle` are handed over by the app; every other one is
/// read from the JSON object under the camelCase form of its name (`device_uid` → `deviceUid`),
/// as Tauri reads it. A key that isn't there reads as `null`: `None` for an `Option`, an error
/// for anything else.
#[proc_macro_attribute]
pub fn command(attr: TokenStream, item: TokenStream) -> TokenStream {
    let options = parse_macro_input!(attr as Options);
    let function = parse_macro_input!(item as ItemFn);
    match wrapper(&options, &function) {
        Ok(wrapper) => quote!(#function #wrapper).into(),
        Err(e) => {
            let e = e.to_compile_error();
            quote!(#function #e).into()
        }
    }
}

fn wrapper(options: &Options, function: &ItemFn) -> syn::Result<proc_macro2::TokenStream> {
    let name = &function.sig.ident;
    let vis = &function.vis;
    let wrapper = format_ident!("__cmd__{}", name);
    let command = name.to_string();
    let mut reads = Vec::new();
    let mut passed = Vec::new();
    for (i, arg) in function.sig.inputs.iter().enumerate() {
        let FnArg::Typed(arg) = arg else {
            return Err(syn::Error::new_spanned(arg, "a command can't take `self`"));
        };
        let Pat::Ident(pat) = &*arg.pat else {
            return Err(syn::Error::new_spanned(&arg.pat, "a command's arguments must be plain names"));
        };
        let raw = pat.ident.to_string();
        let raw = raw.trim_start_matches("r#");
        let key = if options.snake_case { raw.to_string() } else { raw.to_lower_camel_case() };
        let local = format_ident!("__tauri_a{}", i);
        reads.push(quote! {
            let #local = ::tauri::__private::CommandArg::from_command(::tauri::__private::CommandItem {
                app: __tauri_app,
                command: #command,
                key: #key,
                args: __tauri_args,
            })?;
        });
        passed.push(local);
    }
    let call = if function.sig.asyncness.is_some() {
        quote!(::tauri::async_runtime::block_on(#name(#(#passed),*)))
    } else {
        quote!(#name(#(#passed),*))
    };
    Ok(quote! {
        #[doc(hidden)]
        #[allow(non_snake_case, unused_imports, clippy::all)]
        #vis fn #wrapper(
            __tauri_app: &::tauri::AppHandle,
            __tauri_args: &::tauri::__private::Value,
        ) -> ::core::result::Result<::tauri::__private::Value, ::tauri::__private::Value> {
            #(#reads)*
            let __tauri_ret = #call;
            use ::tauri::__private::{ResultKind as _, SerializeKind as _};
            (&__tauri_ret).__tauri_kind().into_json(__tauri_ret)
        }
    })
}

struct Commands(Punctuated<Path, Token![,]>);

impl Parse for Commands {
    fn parse(input: ParseStream) -> syn::Result<Self> {
        Ok(Commands(Punctuated::parse_terminated(input)?))
    }
}

fn last(path: &Path) -> syn::Result<&Ident> {
    path.segments.last().map(|s| &s.ident).ok_or_else(|| syn::Error::new(Span::call_site(), "empty command path"))
}

/// `generate_handler![a, module::b, ...]`: a function
/// `fn(&AppHandle, command: &str, args: Value) -> Option<Result<Value, Value>>` that runs the
/// command of that name (the path's last segment), or answers None when there is none.
#[proc_macro]
pub fn generate_handler(input: TokenStream) -> TokenStream {
    let Commands(paths) = parse_macro_input!(input as Commands);
    let mut arms = Vec::new();
    for path in &paths {
        let ident = match last(path) {
            Ok(i) => i.clone(),
            Err(e) => return e.to_compile_error().into(),
        };
        let name = ident.to_string();
        let mut wrapper = path.clone();
        wrapper.segments.last_mut().unwrap().ident = format_ident!("__cmd__{}", ident);
        arms.push(quote!(#name => ::core::option::Option::Some(#wrapper(__tauri_app, &__tauri_args)),));
    }
    quote! {
        |__tauri_app: &::tauri::AppHandle, __tauri_command: &str, __tauri_args: ::tauri::__private::Value|
            -> ::core::option::Option<::core::result::Result<::tauri::__private::Value, ::tauri::__private::Value>> {
            match __tauri_command {
                #(#arms)*
                _ => ::core::option::Option::None,
            }
        }
    }
    .into()
}

/// `command_names![a, module::b, ...]`: the commands' names, as `&'static [&'static str]` (not
/// in Tauri: a native shell lists what it can call, and a test checks that list).
#[proc_macro]
pub fn command_names(input: TokenStream) -> TokenStream {
    let Commands(paths) = parse_macro_input!(input as Commands);
    let mut names = Vec::new();
    for path in &paths {
        match last(path) {
            Ok(i) => names.push(i.to_string()),
            Err(e) => return e.to_compile_error().into(),
        }
    }
    quote!(&[#(#names),*]).into()
}
